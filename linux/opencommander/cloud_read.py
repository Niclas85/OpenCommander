"""Bounded reads of listed cloud objects into private local files."""
from contextlib import contextmanager
from hashlib import sha256
from pathlib import Path
import configparser
import json
import os
import stat
import subprocess
import time

from . import cloud_checksums, cloud_listing, cloud_trash, dropbox_exports, google_documents
from .external_cloud import config_for, remote_for, root_for
from .operations import Cancelled, SafetyError


DOWNLOAD_FAILED = 'Online-Datei konnte nicht geladen werden. / Could not download the online file.'
DOWNLOAD_TIMEOUT = 'Zeitüberschreitung beim Laden der Online-Datei. / Online file download timed out.'
PREVIEW_LIMIT = 2 * 1024**3


def profile_for(main, entry):
    if not entry.member and not entry.directory and not entry.google_native:
        return cloud_trash.location(main, entry.path)
    return None


def _icloud_binding(remote, section):
    # rclone can renew session material without changing the configured Apple ID.
    stable = {key: value for key, value in section.items()
              if key not in ('cookies', 'password', 'trust_token', 'token')}
    return cloud_trash.section_digest(remote, stable)


def listed_version(main, profile, entry, *, directory=False):
    stamp = entry.cloud_stamp
    scope = cloud_trash.remote_scope(main, profile)
    if (entry.directory != directory or entry.link or entry.member or entry.google_native or not stamp or
            stamp[2] is not directory or type(stamp[3]) is not int or
            (not directory and stamp[3] < 0 and not dropbox_exports.is_export(scope, stamp))):
        raise SafetyError(cloud_trash.CHANGED)
    identity_remote = remote_for(profile, '')
    section = cloud_trash.configuration_section(Path(scope['config']), identity_remote, scope['kind'])
    if cloud_trash.section_digest(identity_remote, section) != stamp[0]:
        raise SafetyError(cloud_trash.CHANGED)
    relative = cloud_trash.relative_path(entry.path.relative_to(root_for(main, profile)).as_posix())
    if relative.rsplit('/', 1)[-1] != entry.name:
        raise SafetyError(cloud_trash.CHANGED)
    version = dict(scope=scope, identity_remote=identity_remote, relative=relative, stamp=list(stamp),
                   profile=profile['id'], external=bool(profile.get('external')))
    if scope['kind'] == 'iclouddrive':
        if not version['external']:
            version['icloud_binding'] = _icloud_binding(identity_remote, section)
        if entry.icloud_revision is not None:
            if not entry.icloud_revision:
                raise SafetyError(cloud_trash.CHANGED)
            version['icloud_revision'] = entry.icloud_revision
    return version


def transfer_versions(main, entries):
    versions = {}
    for entry in entries:
        profile = cloud_trash.location(main, entry.path)
        if profile and (profile['kind'] != 'drive' or not (entry.google_native or entry.directory)):
            versions[str(entry.path)] = listed_version(main, profile, entry, directory=entry.directory)
    return versions


def check_binding(main, path, version):
    profile = cloud_trash.location(main, path)
    if (profile is None or profile['id'] != version['profile'] or
            cloud_trash.remote_scope(main, profile) != version['scope']):
        raise cloud_trash.CloudConnectionChanged(cloud_trash.CHANGED)


def _verify_icloud_binding(version):
    scope = version['scope']
    remote = version['identity_remote']
    section = cloud_trash.configuration_section(Path(scope['config']), remote, scope['kind'])
    if 'icloud_binding' in version:
        matches = _icloud_binding(remote, section) == version['icloud_binding']
    else:
        # Older queued copies only saved the full configuration digest.
        matches = cloud_trash.section_digest(remote, section) == version['stamp'][0]
    if not matches:
        raise SafetyError(cloud_trash.CHANGED)
    return section


def verify_version(version, cancel, *, deadline=None):
    scope, stamp, relative = version['scope'], version['stamp'], version['relative']
    parent, _, name = relative.rpartition('/')
    managed_icloud = scope.get('kind') == 'iclouddrive' and not version['external']
    if managed_icloud:
        _verify_icloud_binding(version)
    observed = cloud_trash.fresh_stamp(scope, parent, name, cancel, deadline=deadline)
    if managed_icloud:
        _verify_icloud_binding(version)
    if not cloud_trash.same_object_stamp(scope.get('kind'), stamp, [stamp[0], *observed]):
        raise SafetyError(cloud_trash.CHANGED)
    # rclone may report the same ID, size and timestamp for two Apple versions.
    # Keep the pane's ETag separate from the raw rclone stamp used above.
    if scope['kind'] == 'iclouddrive' and 'icloud_revision' in version:
        from . import icloud_batch_rename as apple

        def check():
            check_read(cancel, deadline if deadline is not None else float('inf'))

        check()
        session = apple.Session(dict(scope, folder=parent), check)
        item = session.item(apple.stamp_id(stamp[1:]))
        session.check_session()
        apple.verify_entry(session, item, name, stamp[1:])
        if item['etag'] != version['icloud_revision']:
            raise SafetyError(cloud_trash.CHANGED)
        if managed_icloud:
            _verify_icloud_binding(version)
    if version['external']:
        digest = cloud_trash.configuration_digest(Path(scope['config']), version['identity_remote'], scope['kind'])
        if digest != stamp[0]:
            raise SafetyError(cloud_trash.CHANGED)


def read_transfer_tree(version, cancel, check):
    verify_version(version, cancel)
    rows = cloud_trash.fresh_rows(version['scope'], version['relative'], cancel, recursive=True)
    if len(rows) > cloud_trash.TREE_LIMIT:
        raise SafetyError('Online-Ordner überschreitet 100.000 Einträge. / Online folder exceeds 100,000 entries.')

    def validate(stamp):
        if not stamp[2] and stamp[3] < 0 and not dropbox_exports.is_export(version['scope'], stamp):
            raise SafetyError(cloud_trash.CHANGED)

    tree = cloud_trash.selection_tree(version['stamp'], rows, check, validate_stamp=validate)
    verify_version(version, cancel)
    return tree


def _icloud_revision(stamp):
    revision = stamp[6] if len(stamp) > 6 else None
    if stamp[2] and not revision:
        revision = stamp[1].partition('#')[2]
    return isinstance(revision, str) and bool(revision.strip())


def _icloud_stamps(version, tree):
    return tree['stamps'] if tree is not None else {'.': version['stamp']}


def _native_icloud_revision_proof(stamps, name, parent, host, cookie, check):
    from . import icloud_batch_rename as icloud

    pending = {}
    for relative, stamp in sorted(stamps.items()):
        if _icloud_revision(stamp):
            continue
        directory, _, leaf = relative.rpartition('/')
        if relative == '.':
            folder, leaf = icloud.drive_id(parent), name
        else:
            folder = icloud.stamp_id(stamps[directory or '.'][1:])
        pending.setdefault(folder, []).append((relative, leaf, stamp))
    if not pending:
        return None

    revisions = {}
    for folder, selection in pending.items():
        check()
        response = icloud.request(host, icloud.FOLDERS, cookie,
                                  [{'drivewsid': folder, 'partialData': False, 'includeHierarchy': False}])
        items = icloud.validated_listing(response, folder, check)
        for relative, leaf, stamp in selection:
            item = items.get(icloud.stamp_id(stamp[1:]))
            if item is None:
                raise SafetyError(cloud_trash.CHANGED)
            icloud.verify_listed_item(item, leaf, stamp[1:])
            revisions[relative] = [item['id'], item['etag']]
    return sha256(json.dumps(revisions, sort_keys=True).encode()).hexdigest()


def verify_download_identity(version, root, cancel, check, *, publishing=False, tree=None):
    """Bind a managed iCloud download to its account, parent and saved revisions."""
    from . import icloud_batch_rename as icloud

    scope = version['scope']
    if scope['kind'] != 'iclouddrive' or version['external']:
        return
    expected_account = root.get('icloud_account')
    if not expected_account and not publishing and root['status'] != 'pending':
        raise SafetyError(
            'iCloud-Kontonachweis fehlt. Auftrag abbrechen und neu kopieren. / '
            'Missing iCloud account proof. Cancel the transfer and copy again.')
    section = _verify_icloud_binding(version)
    # A profile without a saved session can still make a fresh copy. Its
    # partial download must never acquire a new account identity on resume.
    host = cookie = None
    if expected_account or (not publishing and section.get('cookies')):
        check()
        cookie = icloud.cookies(section.get('cookies'))
        host, account_id = icloud.validate_account(cookie)
        check()
        if section != _verify_icloud_binding(version):
            raise SafetyError(cloud_trash.CHANGED)
        if expected_account and expected_account != account_id:
            raise cloud_trash.CloudConnectionChanged(cloud_trash.CHANGED)
        root['icloud_account'] = account_id

    folder, _, name = version['relative'].rpartition('/')
    parent = icloud.ROOT
    if folder or scope['remote'].partition(':')[2]:
        expected = root.get('icloud_parent_id')
        if not expected and root['status'] != 'pending':
            # An older partial copy has no evidence of the original parent.
            raise SafetyError(
                'iCloud-Ordnerkennung fehlt. Auftrag abbrechen und neu kopieren. / '
                'Missing iCloud parent ID. Cancel the transfer and copy again.')
        identity, directory, *_ = cloud_trash.directory_stamp(dict(scope, folder=folder), cancel, download=True)
        _verify_icloud_binding(version)
        if not directory or (expected and not cloud_trash.same_directory_identity('iclouddrive', expected, identity)):
            raise SafetyError(cloud_trash.CHANGED)
        if not expected:
            root['icloud_parent_id'] = identity
        parent = identity.partition('#')[0]

    saved_proof = root.get('icloud_native_revision_proof')
    # Never add a revision proof to an already interrupted transfer.
    capture = (root['status'] == 'pending' and 'icloud_binding' in version and host is not None
               and bool(version.get('stamp')))
    if saved_proof or capture:
        if host is None:
            raise SafetyError(cloud_trash.CHANGED)
        stamps = _icloud_stamps(version, tree)
        observed = _native_icloud_revision_proof(stamps, name, parent, host, cookie, check)
        if section != _verify_icloud_binding(version) or (saved_proof and saved_proof != observed):
            raise SafetyError(cloud_trash.CHANGED)
        if observed:
            root['icloud_native_revision_proof'] = observed


def require_resume_revisions(version, tree, root=None):
    """Do not reuse partial iCloud data on the strength of names or timestamps."""
    if version['scope']['kind'] != 'iclouddrive' or version['external']:
        return
    if root and root.get('icloud_native_revision_proof'):
        return  # Verified against Apple by verify_download_identity before any read.
    if not all(map(_icloud_revision, _icloud_stamps(version, tree).values())):
        raise SafetyError(
            'iCloud-Version fehlt. Auftrag abbrechen, Ansicht aktualisieren und neu kopieren. / '
            'Missing iCloud revision. Cancel the transfer, refresh the view and copy again.')


def verify_transfer(version, tree, cancel, check):
    if tree is None:
        verify_version(version, cancel)
        return

    observed = read_transfer_tree(version, cancel, check)
    if (tree.keys() != observed.keys() or tree['children'] != observed['children'] or
            not cloud_trash.same_tree_stamps(version['scope'].get('kind'), tree['stamps'], observed['stamps'])):
        raise SafetyError(cloud_trash.CHANGED)


def export_versions(version, tree):
    if version['scope']['kind'] != 'dropbox':
        return {}
    stamps = tree['stamps'] if tree is not None else {'.': version['stamp']}
    return {relative: dict(version, stamp=stamp, relative=version['relative'] + '/' + relative if relative != '.'
                          else version['relative']) for relative, stamp in stamps.items()
            if dropbox_exports.is_export(version['scope'], stamp)}


def check_read(cancel, deadline):
    if cancel.is_set():
        raise Cancelled('Cancelled')
    if time.monotonic() >= deadline:
        raise TimeoutError(DOWNLOAD_TIMEOUT)


def read_bounded(args, target, size, cancel, report, *, deadline, idle_timeout, env, error=DOWNLOAD_FAILED):
    check_read(cancel, deadline)
    report(0, size)
    previous = 0
    idle_deadline = time.monotonic() + idle_timeout
    with target.open('xb') as output, subprocess.Popen(
            args, stdin=subprocess.DEVNULL, stdout=output, stderr=subprocess.DEVNULL,
            env=env) as process:
        try:
            while process.poll() is None:
                check_read(cancel, deadline)
                current = target.stat().st_size
                if current > size:
                    raise SafetyError(cloud_trash.CHANGED)
                if current > previous:
                    previous = current
                    idle_deadline = time.monotonic() + idle_timeout
                    report(current, size)
                if time.monotonic() >= idle_deadline:
                    raise TimeoutError(DOWNLOAD_TIMEOUT)
                try:
                    process.wait(timeout=.1)
                except subprocess.TimeoutExpired:
                    continue
            if process.returncode:
                raise SafetyError(error)
        finally:
            if process.poll() is None:
                process.kill()
                process.wait()
    check_read(cancel, deadline)
    if target.stat().st_size != size:
        raise SafetyError(cloud_trash.CHANGED)


def download(version, target, cancel, report=lambda *_: None, *, prefix=None, timeout=900, idle_timeout=30,
             still_selected=lambda: True, error=DOWNLOAD_FAILED, export_limit=PREVIEW_LIMIT, decode=None):
    scope, stamp, relative = version['scope'], version['stamp'], version['relative']
    deadline = time.monotonic() + timeout

    def check():
        check_read(cancel, deadline)

    def check_version():
        check()
        if not still_selected():
            raise SafetyError(cloud_trash.CHANGED)
        verify_version(version, cancel, deadline=deadline)
        check()

    check_version()
    if dropbox_exports.is_export(scope, stamp):
        dropbox_exports.download(version, target, limit=export_limit, check=check, report=report, confirm=check_version)
        if decode is None:
            return target
        result = decode(target)
        check_version()
        return result
    size = stamp[3] if prefix is None else min(stamp[3], prefix)
    full = size == stamp[3]
    flags = ['--drive-skip-gdocs=true'] if scope['kind'] == 'drive' else []
    args = cloud_trash.provider_command(scope) + [
        *flags, 'cat', '--count', str(size + int(full)), '--', cloud_trash.scoped_remote(scope, relative)]
    read_bounded(args, target, size, cancel, report, deadline=deadline, idle_timeout=idle_timeout,
                 env=cloud_trash.environment(), error=error)
    if full:
        algorithm, expected = cloud_checksums.provider_checksum(stamp)
        if expected is not None:
            proof = google_documents.snapshot(target, limit=size, minimum=size, algorithm=algorithm,
                                              check=check, error=error)
            if proof[algorithm] != expected:
                raise SafetyError(cloud_trash.CHANGED)
    # A preview is only current once both the download and decoding are done.
    result = target if decode is None else decode(target)
    check_version()
    report(size, size)
    return result


def preview(main, profile, entry, target, cancel, report=lambda *_: None, *, limit=PREVIEW_LIMIT,
            prefix=None, timeout=900, idle_timeout=30, decode=None):
    version = listed_version(main, profile, entry)
    if version['stamp'][3] > limit:
        from .i18n import text
        message = text(getattr(main, 'language', 'en'), 'cloud_preview_too_large')
        raise SafetyError(message.format(limit=limit // 1024**2))
    return download(version, Path(target), cancel, report, prefix=prefix, timeout=timeout, idle_timeout=idle_timeout,
                    still_selected=lambda: cloud_trash.location(main, entry.path) == profile, export_limit=limit,
                    decode=decode)


def server_config_digest(section):
    return sha256(json.dumps(dict(section), sort_keys=True).encode()).hexdigest()


def server_transport(profile):
    return profile['kind'], profile.get('tls_ca_path'), profile.get('tls_ca_sha256')


def server_image_supported(profile):
    return profile.get('kind') in ('ftp', 'ftps') or (
        profile.get('kind') == 'sftp' and (
            profile.get('auth_mode') == 'password' or
            profile.get('auth_mode') == 'key' and not profile.get('secret_required') and
            not profile.get('agent_key')))


def read_sftp_image_key(section):
    """Read the selected private key without making a persistent copy."""
    if (section.get('key_use_agent', 'false') != 'false' or section.get('key_pem') or
            not section.get('key_file')):
        raise ValueError('A standalone SFTP key is required')
    fd = os.open(section['key_file'], os.O_RDONLY | os.O_NONBLOCK)
    with os.fdopen(fd, 'rb') as stream:
        info = os.fstat(fd)
        if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or
                info.st_mode & 0o077 or not 0 < info.st_size <= 1024**2):
            raise ValueError('Invalid SFTP private key file')
        key = stream.read(1024**2 + 1)
        if len(key) != info.st_size:
            raise ValueError('SFTP private key file changed')
        return key


@contextmanager
def sftp_image_key_snapshot(section, binding):
    from .media_fetch import MediaVersionChanged

    if binding is None:
        yield section
        return

    import fcntl

    try:
        key = read_sftp_image_key(section)
        if sha256(key).hexdigest() != binding:
            raise MediaVersionChanged()
        descriptor = os.memfd_create('opencommander-sftp-preview', os.MFD_CLOEXEC | os.MFD_ALLOW_SEALING)
    except (OSError, ValueError) as error:
        raise MediaVersionChanged() from error

    with os.fdopen(descriptor, 'wb') as snapshot:
        os.fchmod(descriptor, 0o600)
        snapshot.write(key)
        snapshot.flush()
        fcntl.fcntl(descriptor, fcntl.F_ADD_SEALS,
                    fcntl.F_SEAL_WRITE | fcntl.F_SEAL_GROW | fcntl.F_SEAL_SHRINK | fcntl.F_SEAL_SEAL)
        # rclone gets only the name of this owner-private, immutable file
        # descriptor, never the private key bytes in its environment or argv.
        yield dict(section, key_file=f'/proc/{os.getpid()}/fd/{descriptor}')


def remember_server_image_mount(main, profile, root, section, env, host_keys=(), key_digest=None):
    """Bind reads to the verified server configuration used for the mount."""
    from .provider_mounts import rclone_mount

    identifier = profile['id']
    prefix = 'RCLONE_CONFIG_' + identifier.upper() + '_'
    mounts = main.__dict__.setdefault('server_image_mounts', {})
    mounts.pop(identifier, None)
    mount = rclone_mount(root)
    overrides = {name.upper() for name in env if name.upper().startswith('RCLONE_')}
    permitted = {prefix + 'PASS'} if profile.get('server_login') else set()
    backend = section.get('type')
    sftp_key = backend == 'sftp' and profile.get('auth_mode') == 'key'
    if (mount and mount[0] == root and overrides <= permitted and
            (backend == 'ftp' or backend == 'sftp' and host_keys and (not sftp_key or key_digest))):
        mounts[identifier] = (mount, server_config_digest(section), profile.get('remote_directory', ''),
                              server_transport(profile), host_keys, key_digest)


def server_image_profile(main, entry):
    for profile in getattr(main, 'online_profiles', ()):
        if (server_image_supported(profile) and profile['id'] in getattr(main, 'server_image_mounts', {}) and
                entry.path.is_relative_to(root_for(main, profile))):
            try:
                cloud_trash.relative_path(entry.path.relative_to(root_for(main, profile)).as_posix())
            except SafetyError:
                return None
            return profile
    return None


def server_image(main, profile, entry, target, cancel, report, *, limit, timeout, idle_timeout, decode):
    from . import rclone_runtime, server_connections
    from .desktop import preview_source_stamp
    from .media_fetch import MediaVersionChanged
    from .provider_mounts import rclone_mount

    deadline = time.monotonic() + timeout
    identifier = profile['id']
    root = root_for(main, profile)
    binding = main.server_image_mounts.get(identifier)
    if not binding or entry.link or entry.directory or not 0 <= entry.size <= limit:
        raise MediaVersionChanged()
    mount, config_digest, directory, transport, host_keys, key_digest = binding

    def verify_mount():
        check_read(cancel, deadline)
        if (main.server_image_mounts.get(identifier) != binding or server_transport(profile) != transport or
                rclone_mount(entry.path) != mount or
                server_image_profile(main, entry) != profile):
            raise MediaVersionChanged()

    verify_mount()
    config = configparser.ConfigParser(interpolation=None)
    config.read(config_for(main, profile), encoding='utf-8')
    if not config.has_section(identifier) or server_config_digest(config[identifier]) != config_digest:
        raise MediaVersionChanged()
    config_section = dict(config[identifier])
    tls_flags = ()
    if profile['kind'] == 'ftps':
        tls_flags = server_connections.ftps_flags(profile, config_section)
        if ca_path := profile.get('tls_ca_path'):
            # All child requests must use the same verified public CA, even
            # if the original certificate file changes during the preview.
            with Path(ca_path).open('rb') as source:
                ca_bytes = source.read(2 * 1024**2 + 1)
            if sha256(ca_bytes).hexdigest() != profile.get('tls_ca_sha256'):
                raise MediaVersionChanged()
            ca_copy = target.with_name('server-ca.pem')
            with ca_copy.open('xb') as snapshot:
                snapshot.write(ca_bytes)
            tls_flags = (*tls_flags[:-1], str(ca_copy))
    elif profile['kind'] == 'sftp':
        if not host_keys or server_connections.sftp_host_keys(config_section) != host_keys:
            raise MediaVersionChanged()
        known_hosts = target.with_name('known_hosts')
        with known_hosts.open('x', encoding='utf-8') as snapshot:
            snapshot.write('\n'.join(host_keys) + '\n')
        config_section['known_hosts_file'] = str(known_hosts)

    relative = cloud_trash.relative_path(entry.path.relative_to(root).as_posix())
    separator = '/' if directory and not directory.endswith('/') else ''
    remote = identifier + ':' + directory + separator + relative
    executable = rclone_runtime.binary()
    if not executable:
        raise OSError(DOWNLOAD_FAILED)
    before = preview_source_stamp(entry.path, cancel, remote=True)
    if (before is None or tuple(before[2:4]) != (stat.S_IFREG, entry.size) or
            entry.file_stamp is not None and list(entry.file_stamp) != before):
        raise MediaVersionChanged()

    with sftp_image_key_snapshot(config_section, key_digest) as config_section:
        prefix = 'RCLONE_CONFIG_' + identifier.upper() + '_'
        credentials = server_connections.credential_environment(main, profile)
        env = server_connections.clean_rclone_environment(credentials)
        # Use the checked section as a process-local remote. No second config or
        # credential file is written, and unrelated rclone overrides stay out.
        env.update({prefix + key.upper(): value for key, value in config_section.items()})
        if prefix + 'PASS' in credentials:
            env[prefix + 'PASS'] = credentials[prefix + 'PASS']
        verify_mount()
        command = [executable, '--config', os.devnull, '--ask-password=false', *tls_flags,
                   '--contimeout', '5s', '--timeout', '15s', '--retries', '1', '--low-level-retries', '1']

        def fresh_server_version():
            row = cloud_listing.query(command + ['lsjson', '--stat', '--no-mimetype', '--', remote],
                                      cancel, deadline, environment=env, single_item=True)
            if row.get('Name') != entry.name or row.get('IsDir') is not False or row.get('Size') != entry.size:
                raise MediaVersionChanged()
            return row.get('ModTime'), row.get('ID')

        version = fresh_server_version()
        read_bounded(command + ['cat', '--count', str(entry.size + 1), '--', remote],
                     target, entry.size, cancel, report, deadline=deadline, idle_timeout=idle_timeout, env=env)
        image = decode(target)
        # A mounted directory can still report the cached stat after a
        # provider-side replacement. Query the server again before showing or
        # enabling removal for the decoded image.
        if fresh_server_version() != version or preview_source_stamp(entry.path, cancel, remote=True) != before:
            raise MediaVersionChanged()
    verify_mount()
    report(entry.size, entry.size)
    return image
