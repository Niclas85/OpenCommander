"""Verify refresh transitions recorded by a managed Windows rclone process."""
from hashlib import sha256
import hmac
import json
from pathlib import Path
import re
import secrets


def _grant(section):
    try:
        value = json.loads(section.get('token', '')).get('refresh_token')
    except (AttributeError, TypeError, ValueError):
        return None
    return sha256(value.encode()).hexdigest() if isinstance(value, str) and value else None


def anchor(section):
    grant = _grant(section)
    if not grant:
        return None
    scope = {key: value for key, value in section.items() if key != 'token'}
    return {'scope': sha256(json.dumps(scope, sort_keys=True).encode()).hexdigest(), 'grant': grant}


def _directory(configuration, remote):
    return Path(configuration).with_name(remote + '.mount-renewals')


def _key(configuration, remote, *, create=False):
    from .windows_native import keyring

    credential = remote + '-mount-renewal'
    value = keyring(configuration, credential, 'lookup')
    if not value and create:
        value = secrets.token_hex(32)
        keyring(configuration, credential, 'store', value)
    return value if value and re.fullmatch(r'[0-9a-f]{64}', value) else None


def environment(configuration, remote, section):
    from .windows_native import protect_private_directory

    observed = anchor(section)
    if not observed:
        return {}
    directory = _directory(configuration, remote)
    directory.mkdir(mode=0o700, exist_ok=True)
    if directory.is_symlink() or directory.is_junction() or not directory.is_dir():
        raise OSError('Invalid cloud mount renewal directory')
    protect_private_directory(directory)
    key = _key(configuration, remote, create=True)
    if not key:
        raise OSError('Could not protect cloud mount renewal credential')
    return {
        'OPENCOMMANDER_MOUNT_RENEWAL_DIRECTORY': str(directory),
        'OPENCOMMANDER_MOUNT_RENEWAL_REMOTE': remote,
        'OPENCOMMANDER_MOUNT_RENEWAL_SCOPE': observed['scope'],
        'OPENCOMMANDER_MOUNT_RENEWAL_KEY': key,
    }


def verified(configuration, remote, previous, observed):
    if (not previous or not observed or observed['scope'] != previous['scope']
            or observed['grant'] == previous['grant']):
        return False
    directory = _directory(configuration, remote)
    try:
        if directory.is_symlink() or directory.is_junction() or not directory.is_dir():
            return False
        key = _key(configuration, remote)
        if not key:
            return False
        key = bytes.fromhex(key)
        after = observed['grant']
        visited = set()
        for _ in range(256):
            if after == previous['grant']:
                return True
            if after in visited:
                return False
            visited.add(after)
            path = directory / (after + '.json')
            if path.is_symlink() or path.is_junction():
                return False
            with path.open('rb') as source:
                receipt = json.loads(source.read(512))
            before, target, signature = (receipt[name] for name in ('Before', 'After', 'Signature'))
            if (target != after or not re.fullmatch(r'[0-9a-f]{64}', before)
                    or not re.fullmatch(r'[0-9a-f]{64}', signature)):
                return False
            payload = '\n'.join(('opencommander-oauth-renewal-v1', remote, previous['scope'], before, after))
            if not hmac.compare_digest(hmac.digest(key, payload.encode(), 'sha256').hex(), signature):
                return False
            after = before
    except (KeyError, OSError, TypeError, ValueError, RuntimeError):
        return False
    return False
