"""Discover current-user rclone mounts without probing cloud files or copying secrets."""
from collections import Counter
import configparser
import hashlib
import json
import os
import re
from pathlib import Path
from .provider_mounts import mount_namespace_path, rclone_mount

from .cloud_config import CLOUD_PROVIDERS as KINDS, is_icloud_drive


def _profile_key(row):
    if not isinstance(row, dict):
        return None
    identifier = row.get('id')
    if isinstance(identifier, str) and re.fullmatch(r'oc_[A-Za-z0-9]+', identifier, re.IGNORECASE):
        return identifier.casefold()
    return None


def _known_profile(row, explicit_scope):
    from .server_connections import SERVER_KINDS

    if (_profile_key(row) is None or not row['id'].startswith('oc_')
            or not isinstance(row.get('name'), str) or not row['name'].strip()
            or not isinstance(row.get('kind'), str) or row['kind'] not in KINDS.union(SERVER_KINDS)
            or row.get('external') or any(field in row for field in ('remote_base', 'mount_root', 'config_path'))):
        return False
    scope = row.get('remote_directory', None if explicit_scope else '')
    if not isinstance(scope, str) or '\x00' in scope:
        return False
    if row['kind'] in KINDS and scope:
        return '\\' not in scope and all(part not in ('', '.', '..') for part in scope.split('/'))
    return True


def read_windows_profiles(value, scope_version):
    """Return usable connections and opaque records that must survive edits."""
    if str(scope_version) not in ('0', '1'):
        raise ValueError('Unsupported online connection storage version')
    rows = json.loads(value)
    if not isinstance(rows, list):
        raise ValueError('Online connection storage must contain a list')
    identities = Counter(_profile_key(row) for row in rows)
    explicit_scope = str(scope_version) == '1'
    profiles, unavailable = [], []
    for row in rows:
        if _known_profile(row, explicit_scope) and identities[_profile_key(row)] == 1:
            profiles.append(row)
        else:
            unavailable.append(row)
    return profiles, unavailable


def encode_windows_profiles(profiles, value, scope_version):
    """Never overwrite unreadable storage or reuse a quarantined connection ID."""
    _, retained = read_windows_profiles(value, scope_version)
    known = [dict(row, remote_directory=row.get('remote_directory', '')) for row in profiles]
    identities = Counter(_profile_key(row) for row in known + retained)
    if any(not _known_profile(row, True) or identities[_profile_key(row)] != 1 for row in known):
        raise ValueError('Invalid or ambiguous online connection')
    return json.dumps(known + retained, ensure_ascii=False)


def root_for(main, profile):
    if profile.get('external'):
        return Path(profile['mount_root'])
    from .online_ui import mount_path
    return mount_path(main.state_dir, profile['id'])


def profile_at_path(main, path, kinds=None):
    """Resolve a saved profile without inspecting files on the mounted drive."""
    path = mount_namespace_path(path)
    mounted = rclone_mount(path) if os.name == 'nt' else None
    for profile in main.online_profiles + getattr(main, 'external_cloud_profiles', []):
        if kinds is not None and profile['kind'] not in kinds:
            continue
        root = mount_namespace_path(root_for(main, profile))
        if mounted is not None and root != mounted[0]:
            continue
        if path.is_relative_to(root):
            relative = path.relative_to(root).as_posix()
            return profile, '' if relative == '.' else relative
    return None


def config_for(main, profile):
    if profile.get('external'):
        return Path(profile['config_path'])
    # Profile startup and connection setup prepare this protected file. Looking
    # up its path must not reopen it for writing before requests can coalesce.
    from .online_ui import private_config_path
    return private_config_path(main.state_dir)


def remote_for(profile, relative):
    base = profile.get('remote_base', profile['id'] + ':' + profile.get('remote_directory', ''))
    if not relative:
        return base
    has_path = bool(base.partition(':')[2])
    separator = '/' if has_path and not base.endswith('/') else ''
    return base + separator + relative


def discover(proc=Path('/proc'), home=None):
    if os.name == 'nt':
        from .windows_mounts import discover as windows_discover
        return windows_discover()
    from .provider_mounts import rclone_mount
    result = []
    home = Path(home or Path.home())
    try:
        processes = list(proc.iterdir())
    except OSError:
        return []
    for process in processes:
        if not process.name.isdigit():
            continue
        try:
            if process.stat().st_uid != os.getuid():
                continue
            args = (process / 'cmdline').read_bytes().decode().rstrip('\0').split('\0')
            if Path(args[0]).name != 'rclone' or 'mount' not in args:
                continue
            index = args.index('mount')
            remote, root = args[index + 1:index + 3]
            if ':' not in remote or not os.path.isabs(root):
                continue
            # Command-line namespace overrides must not accidentally share a different object.
            if any(a.split('=')[0] in {'--drive-root-folder-id', '--drive-shared-with-me', '--drive-team-drive',
                                      '--onedrive-drive-id', '--onedrive-root-folder-id'} for a in args):
                continue
            root = Path(os.path.abspath(root))
            mounted = rclone_mount(root)
            if not mounted or mounted[0] != root:
                continue
            config = home / '.config/rclone/rclone.conf'
            if '--config' in args:
                config = Path(args[args.index('--config') + 1])
            else:
                configured = next((a.split('=', 1)[1] for a in args if a.startswith('--config=')), None)
                if configured:
                    config = Path(configured)
            if not config.is_absolute() or config.stat().st_uid != os.getuid():
                continue
            parser = configparser.ConfigParser(interpolation=None)
            parser.read(config)
            section = remote.split(':', 1)[0]
            settings = parser[section]
            kind = settings.get('type')
            if kind == 'iclouddrive' and not is_icloud_drive(settings):
                continue
            if kind not in KINDS:
                continue
            result.append(dict(id='external_' + hashlib.sha256(str(root).encode()).hexdigest()[:16],
                               kind=kind, name=root.name, external=True, mount_root=str(root),
                               config_path=str(config), remote_base=remote))
        except (OSError, ValueError, IndexError, KeyError, configparser.Error, UnicodeError):
            continue
    return list({row['mount_root']: row for row in result}.values())
