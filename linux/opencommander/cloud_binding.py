"""Persist which provider configuration a Windows cloud place may use."""
from contextlib import contextmanager
import configparser
import json
import os
from pathlib import Path
import re
from tempfile import NamedTemporaryFile
from threading import RLock
from secrets import token_hex

from .cloud_listing import CloudAccountCheckError


_lock = RLock()


_BINDING_CHANGED = ('Cloud-Konto geändert. Kontobindung erneut bestätigen. / '
                    'Cloud account changed. Confirm the account binding again.')
_PREVIOUS_ACCOUNT = ('Der gespeicherte Vorgang gehört zum bisherigen Cloud-Konto. / '
                     'The saved operation belongs to the previous cloud account.')
_TRANSFER_ACCOUNT_CHANGED = ('Stelle die ursprüngliche Cloud-Verbindung wieder her und wähle «Fortsetzen».',
                             'Reconnect the original cloud account, then choose Resume.')


class CloudBindingChanged(CloudAccountCheckError):
    reconfirm_binding = True

    def __init__(self):
        super().__init__(_BINDING_CHANGED)


def describe_transfer_failure(message, *, german, can_resume=False):
    if message in (_BINDING_CHANGED, _PREVIOUS_ACCOUNT, ' / '.join(_TRANSFER_ACCOUNT_CHANGED)):
        return _TRANSFER_ACCOUNT_CHANGED[0 if german else 1]
    from .cloud_listing import _CLOUD_ACCESS_DENIED, _CLOUD_RATE_LIMIT, _CLOUD_STORAGE_FULL
    if message in (_CLOUD_STORAGE_FULL, _CLOUD_ACCESS_DENIED, _CLOUD_RATE_LIMIT):
        return message.split(' / ', 1)[0 if german else 1]
    from .transfer_store import READ_ONLY_RECOVERY_DATA
    if message in (READ_ONLY_RECOVERY_DATA, 'attempt to write a readonly database'):
        summary = ('Wiederaufnahmedaten konnten nicht gespeichert werden. Das Profil ist schreibgeschützt.'
                   if german else READ_ONLY_RECOVERY_DATA)
        summary += (' Prüfe den Speicherplatz, den Schreibzugriff auf das Profil und die Übertragung.'
                    if german else ' Check free space, write access to the profile and the transfer.')
        if can_resume:
            summary += ' Wähle danach «Fortsetzen».' if german else ' Then choose Resume.'
        return summary
    if message.startswith(('[Errno 28]', '[WinError 39]', '[WinError 112]')):
        summary = 'Nicht genügend Speicherplatz.' if german else 'Not enough free space.'
        if can_resume:
            summary += (' Platz freigeben und »Fortsetzen« wählen.' if german else
                        ' Free up space, then choose Resume.')
        return summary + '\n' + message
    if message.startswith(('[WinError 5]', '[Errno 13]')):
        summary = ('Zugriff verweigert. Prüfe den Lesezugriff auf die Quelle und den Schreibzugriff auf das Ziel.'
                   if german else 'Access denied. Check read access to the source and write access to the destination.')
        if can_resume:
            summary += ' Wähle danach «Fortsetzen».' if german else ' Then choose Resume.'
        return summary + '\n' + message
    return message


def _path(configuration, identifier):
    if not re.fullmatch(r'oc_[A-Za-z0-9]+', identifier):
        raise ValueError('Invalid cloud profile identifier')
    return Path(configuration).with_name(f'{identifier}.binding.json')


def _read(path):
    try:
        state = json.loads(path.read_text(encoding='utf-8'))
    except FileNotFoundError:
        return {}
    digest = re.compile(r'[0-9a-f]{64}')
    if (not isinstance(state, dict) or state.get('version') != 1
            or any(not isinstance(state.get(key), str) or not digest.fullmatch(state[key])
                   for key in ('identity', 'current'))
            or ('pending' in state and (not isinstance(state['pending'], str) or not digest.fullmatch(state['pending'])))
            or not isinstance(state.get('retired', []), list)):
        raise ValueError('Invalid cloud account binding')
    anchor = state.get('mount_anchor')
    if 'mount_anchor' in state and (not isinstance(anchor, dict)
            or any(not isinstance(anchor.get(key), str) or not digest.fullmatch(anchor[key])
                   for key in ('scope', 'grant'))):
        raise ValueError('Invalid cloud mount renewal anchor')
    for binding in state.get('retired', []):
        if not isinstance(binding, dict) or any(
                not isinstance(binding.get(key), str) or not digest.fullmatch(binding[key])
                for key in ('identity', 'fingerprint')):
            raise ValueError('Invalid previous cloud account binding')
    return state


def _write(path, state):
    temporary = None
    try:
        with NamedTemporaryFile(mode='w', encoding='utf-8', dir=path.parent, prefix='.binding-',
                                delete=False) as stream:
            temporary = Path(stream.name)
            json.dump({**state, 'version': 1}, stream)
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(temporary, path)
    finally:
        if temporary is not None:
            temporary.unlink(missing_ok=True)


def fingerprint(section):
    # Sign-in cookies are renewable session state. iCloud's configured Apple ID
    # is the stable account selector and stays part of the fingerprint.
    from .cloud_trash import _section_identity
    if section.get('type') == 'iclouddrive':
        section = {key: value for key, value in section.items() if key not in ('cookies', 'trust_token', 'password')}
    return _section_identity(section)


def _configured_fingerprint(configuration, profile):
    from .cloud_trash import _read_section
    return fingerprint(_read_section(configuration, profile))


def check(configuration, profile, *, snapshot=None):
    """Record a place on first use and reject later independent changes."""
    from .cloud_trash import _read_section, _section_identity

    path = _path(configuration, profile['id'])
    with _lock:
        section = _read_section(configuration, profile)
        observed = fingerprint(section)
        if snapshot is not None and observed != fingerprint(snapshot):
            raise CloudBindingChanged()
        state = _read(path)
        if not state:
            # Adopt a legacy place using the identity already saved in its jobs.
            identity = _section_identity(section)
            _write(path, dict(current=observed, identity=identity))
            return identity
        previously_anchored = state.get('mount_anchor')
        if previously_anchored:
            from . import mount_renewal

            current_anchor = mount_renewal.anchor(section)
        if observed not in (state['current'], state.get('pending')):
            if not previously_anchored or not mount_renewal.verified(configuration, profile['id'],
                                                                    previously_anchored, current_anchor):
                raise CloudBindingChanged()
        if state['current'] != observed or 'pending' in state:
            # The resulting grant is recoverable after interruption, and a
            # later mount refresh starts from the newly accepted connection.
            state['current'] = observed
            state.pop('pending', None)
            if previously_anchored:
                if current_anchor and current_anchor['scope'] == previously_anchored['scope']:
                    state['mount_anchor'] = current_anchor
                else:
                    state.pop('mount_anchor', None)
            _write(path, state)
        return state['identity']


def mount_environment(configuration, profile):
    from . import mount_renewal
    from .cloud_trash import _read_section

    path = _path(configuration, profile['id'])
    with _lock:
        section = _read_section(configuration, profile)
        check(configuration, profile, snapshot=section)
        environment = mount_renewal.environment(configuration, profile['id'], section)
        if environment:
            state = _read(path)
            anchor = mount_renewal.anchor(section)
            if state.get('mount_anchor') != anchor:
                _write(path, dict(state, mount_anchor=anchor))
        return environment


@contextmanager
def renewing(configuration, identifier, before, after):
    """Persist both known fingerprints before replacing the private token file."""
    path = _path(configuration, identifier)
    with _lock:
        state = _read(path)
        previous, next_ = fingerprint(before), fingerprint(after)
        if state and previous not in (state['current'], state.get('pending')):
            raise CloudBindingChanged()
        if previous == next_:
            yield
            return
        if not state:
            from .cloud_trash import _section_identity

            state = dict(identity=_section_identity(before))
        _write(path, dict(state, current=previous, pending=next_))
        yield
        state.pop('pending', None)
        if state.get('mount_anchor'):
            from .mount_renewal import anchor

            updated = anchor(after)
            if updated and updated['scope'] == state['mount_anchor']['scope']:
                state['mount_anchor'] = updated
            else:
                state.pop('mount_anchor', None)
        _write(path, dict(state, current=next_))


def mount_generation(root):
    """Resolve a managed Windows cloud mount to its account generation."""
    from .online_ui import private_config_path
    from .server_connections import read_config

    root = Path(root)
    suffix = '-online-mounts'
    if (not root.parent.name.endswith(suffix) or root.parent.name == suffix
            or not re.fullmatch(r'oc_[A-Za-z0-9]+', root.name)):
        return None
    state_dir = root.parent.with_name(root.parent.name.removesuffix(suffix))
    configuration = private_config_path(state_dir)
    with _lock:
        state = _read(_path(configuration, root.name))
        if not state:
            return None
        try:
            kind = read_config(configuration).get(root.name, 'type', fallback='')
        except configparser.Error:
            raise CloudBindingChanged() from None
        profile = dict(id=root.name, kind=kind)
        return profile_generation(configuration, profile)


def path_generation(path):
    from .provider_mounts import rclone_mount

    mount = rclone_mount(path)
    return mount_generation(mount[0]) if mount else None


def profile_generation(configuration, profile):
    with _lock:
        identity = check(configuration, profile)
        state = _read(_path(configuration, profile['id']))
        # Existing queues and receipts recorded only the path for the first
        # account. They remain valid when that exact binding is reactivated.
        retired = state.get('retired', [])
        return identity if retired and identity != retired[0]['identity'] else None


def require_profile_generation(main, profile, required, *, for_transfer=False):
    from .cloud_config import CLOUD_PROVIDERS
    from .external_cloud import config_for

    if os.name != 'nt' or profile['kind'] not in CLOUD_PROVIDERS:
        return
    try:
        matches = profile_generation(config_for(main, profile), profile) == required.get('cloud_binding')
    except CloudBindingChanged:
        if not for_transfer:
            raise
        matches = False
    if not matches:
        message = ' / '.join(_TRANSFER_ACCOUNT_CHANGED) if for_transfer else _PREVIOUS_ACCOUNT
        raise CloudAccountCheckError(message)


def preview(configuration, profile):
    path = _path(configuration, profile['id'])
    with _lock:
        return _read(path), _configured_fingerprint(configuration, profile)


def confirm(configuration, profile, expected):
    """Approve exactly the state displayed by the preview."""
    path = _path(configuration, profile['id'])
    with _lock:
        state, observed = preview(configuration, profile)
        if (state, observed) != expected:
            raise CloudBindingChanged()
        if not state:
            return check(configuration, profile)
        if observed not in (state['current'], state.get('pending')):
            retired = state.setdefault('retired', [])
            known = next((row['identity'] for row in retired if row['fingerprint'] == observed), None)
            previous = dict(identity=state['identity'], fingerprint=state['current'])
            if previous not in retired:
                retired.append(previous)
            state['identity'] = known or token_hex(32)
            state.pop('mount_anchor', None)
        state['current'] = observed
        state.pop('pending', None)
        _write(path, state)
        return state['identity']
