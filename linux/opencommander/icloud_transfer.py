"""Provider identity checks for resumable copies from app-owned iCloud Drive locations."""
import configparser
from contextlib import contextmanager
from hashlib import sha256
import json
from pathlib import Path
import re
from tempfile import TemporaryDirectory
import time
import unicodedata

from . import rclone_runtime
from .cloud_listing import query
from .operations import SafetyError

_CHANGED = ('iCloud-Quelle oder Verbindung wurde geändert. Gespeicherter Zwischenstand bleibt erhalten. / '
            'iCloud source or connection changed. Saved progress has been retained.')
_UNAVAILABLE = ('iCloud-Dateiversion konnte nicht geprüft werden. Verbindung prüfen und erneut fortsetzen. / '
                'Could not verify the iCloud file version. Check the connection and resume again.')


def _canonical_name(value):
    return unicodedata.normalize('NFC', value).casefold()


@contextmanager
def scoped_config(main, profile):
    from .cloud_trash import _read_section
    from .external_cloud import config_for
    from .online_ui import private_config

    section = _read_section(config_for(main, profile), profile)
    with TemporaryDirectory(prefix='opencommander-icloud-read-') as directory:
        config = private_config(Path(directory))
        scoped = configparser.ConfigParser(interpolation=None)
        scoped[profile['id']] = section
        with config.open('w', encoding='utf-8') as stream:
            scoped.write(stream)
        yield config


def _fingerprint(binary, main, source, profile, required, relative, selected, cancel):
    from .cloud_binding import require_profile_generation
    from .cloud_trash import _environment
    from .external_cloud import profile_at_path, remote_for

    require_profile_generation(main, profile, required, for_transfer=True)
    identifier, _, remote_path = remote_for(profile, relative).partition(':')
    parts = remote_path.split('/')
    if (identifier != profile['id'] or not re.fullmatch(r'oc_[A-Za-z0-9]+', identifier)
            or any(not part or part in ('.', '..') or '\\' in part for part in parts)):
        raise SafetyError(_UNAVAILABLE)
    deadline = time.monotonic() + 50
    with scoped_config(main, profile) as config:
        def request(tree):
            command = 'opencommander-tree-proof' if tree else 'opencommander-path-proof'
            return query([binary, 'backend', command, '--json', '--config', str(config),
                          '--contimeout', '8s', '--timeout', '15s', '--retries', '1',
                          '--low-level-retries', '1', '--', identifier + ':', remote_path],
                         cancel, deadline, environment=_environment(), provider_kind='iclouddrive', result_type=dict)

        is_tree = selected is not None and selected[1] is True
        proof = request(is_tree)
        if selected is None and proof.get('directory') is True:
            is_tree = True
            proof = request(True)
    root = proof.get('root') if is_tree else proof
    if not isinstance(root, dict):
        raise SafetyError(_UNAVAILABLE)
    components = root.get('components')
    if (proof.get('version') != 1 or root.get('version') != 1
            or not re.fullmatch(r'icloud:[a-f0-9]{64}', str(root.get('namespace', '')))
            or not isinstance(components, list) or not all(isinstance(part, str) for part in components)
            or [_canonical_name(part) for part in components] != [_canonical_name(part) for part in parts]
            or type(root.get('directory')) is not bool or root['directory'] != is_tree
            or not all(isinstance(root.get(key), str) and root[key] for key in ('itemID', 'parentID', 'etag'))
            or is_tree and not isinstance(proof.get('entries'), list)):
        raise SafetyError(_UNAVAILABLE)
    if selected:
        listed_id = selected[0]
        listed_etag = selected[4] if len(selected) > 4 else None
        if is_tree and isinstance(listed_id, str):
            # rclone includes the revision in directory IDs and omits it from directory metadata.
            listed_id, separator, folder_etag = listed_id.partition('#')
            if separator and root['etag'] != folder_etag:
                raise SafetyError(_CHANGED)
        if (root['itemID'] != listed_id or root['directory'] != selected[1]
                or listed_etag and root['etag'] != listed_etag):
            raise SafetyError(_CHANGED)
    if profile_at_path(main, source, {'iclouddrive'}) != (profile, relative):
        raise SafetyError(_CHANGED)
    require_profile_generation(main, profile, required, for_transfer=True)
    return sha256(json.dumps(proof, sort_keys=True, separators=(',', ':')).encode()).hexdigest()


def prepare_copy(main, job, cancel):
    """Retain a provider proof before staging and verify it again before publishing."""
    from .external_cloud import profile_at_path

    saved = job.get('icloud_source_proofs', {})
    required = {row['id']: row for row in job['profiles'] if row['kind'] == 'iclouddrive'}
    if job.get('move') or not required:
        return None
    binary = rclone_runtime.icloud_binary()
    if binary is None:
        if saved:
            raise SafetyError(_UNAVAILABLE)
        return None
    roots = job['roots']
    pending = job['sources'] if roots is None else (
        row['source'] for row in roots if row['status'] in ('pending', 'copying', 'publishing', 'published'))
    sources = {}
    selections = job.get('icloud_source_selections', {})
    for source in pending:
        path = Path(source)
        match = profile_at_path(main, path, {'iclouddrive'})
        if not match or match[0]['id'] not in required:
            if source in saved or source in selections:
                raise SafetyError(_CHANGED)
            continue
        profile, relative = match
        if profile.get('external'):
            if source in saved or source in selections:
                raise SafetyError(_CHANGED)
            continue
        binding = (profile, required[profile['id']], relative, selections.get(source))
        current = _fingerprint(binary, main, path, *binding, cancel)
        if saved.get(source, current) != current:
            raise SafetyError(_CHANGED)
        saved[source] = current
        sources[source] = binding
    if not sources:
        return None
    job['icloud_source_proofs'] = saved

    def verify(source):
        if str(source) in sources:
            current = _fingerprint(binary, main, source, *sources[str(source)], cancel)
            if current != saved[str(source)]:
                raise SafetyError(_CHANGED)

    return verify
