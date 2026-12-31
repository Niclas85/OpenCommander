"""Bounded, read-only cloud queries with coalescing and an explicit stale cache."""
from collections import OrderedDict
from contextlib import contextmanager, nullcontext
from datetime import datetime, timedelta, timezone
import json
import os
import re
import subprocess
from pathlib import Path
from tempfile import TemporaryDirectory
import threading
import time
from typing import NamedTuple
from weakref import WeakValueDictionary

from .cloud_config import (icloud_session_expired, icloud_session_message,
                           icloud_web_approval_required, icloud_web_approval_message)
from .platform_support import host_environment


class CloudError(RuntimeError):
    def __init__(self, message, retryable=False, cooldown=10, *, retry_authorization=False, repair_login=False):
        super().__init__(message)
        self.retryable = retryable
        self.cooldown = cooldown
        self.retry_authorization = retry_authorization
        self.repair_login = repair_login


class CloudAuthenticationError(CloudError):
    """The provider rejected the authorization for a file listing."""


class GoogleProjectQuotaError(CloudError):
    """The shared Google application reached its project quota."""


class CloudRequestTimeout(CloudError):
    """The transport did not finish within the caller's deadline."""


class CloudAccountCheckError(CloudError):
    """A listing could not be bound to the current account."""


def account_check_timeout():
    return CloudAccountCheckError('Cloud-Kontoprüfung dauert zu lange. Ordner erneut laden. / '
                                  'Cloud account check timed out. Reload the folder.', True)


def read_account_identity(check, waiters, deadline):
    # A tardy account probe must not hold a folder's serial queue or publish a
    # result after another request has completed. The worker owns no cache state.
    done = threading.Event()
    outcome = []

    def work():
        try:
            outcome.append((check(), None))
        except Exception as error:
            outcome.append((None, error))
        finally:
            done.set()

    if waiters.is_set():
        raise RuntimeError('Abgebrochen / Cancelled')
    if time.monotonic() >= deadline:
        raise account_check_timeout()
    threading.Thread(target=work, daemon=True).start()
    while not waiters.is_set():
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise account_check_timeout()
        if done.wait(min(.05, remaining)):
            if time.monotonic() >= deadline:
                raise account_check_timeout()
            if waiters.is_set():
                break
            identity, error = outcome[0]
            if isinstance(error, CloudAccountCheckError):
                raise error
            if error is not None or identity is None:
                raise CloudAccountCheckError('Cloud-Konto konnte nicht bestätigt werden. Ordner erneut laden. / '
                                             'Could not verify the cloud account. Reload the folder.', True) from None
            return identity
    raise RuntimeError('Abgebrochen / Cancelled')


class CloudRows(list):
    def __init__(self, rows, warning='', *, expires_at=None, retry_at=None):
        super().__init__(rows)
        self.warning = warning
        self.expires_at = expires_at
        self.retry_at = retry_at


class _CachedListing(NamedTuple):
    expires_at: float
    rows: list
    checked_at: datetime
    account: object = None


LISTING_TIMEOUT = 30
_CACHE_LIFETIME = 300
_OAUTH_PROVIDER_NAMES = {'onedrive': 'OneDrive', 'drive': 'Google Drive', 'dropbox': 'Dropbox'}
_RENEWED_LISTING_UNAVAILABLE = ('Cloud-Dateiliste konnte vorübergehend nicht geladen werden. Ordner erneut laden. / '
                                'Could not load the cloud file list temporarily. Reload the folder.')


class _TokenRenewal:
    def __init__(self):
        self.cancel = threading.Event()
        self.finished = threading.Event()
        self.error = None


def _oauth_expiry(section):
    if section.get('type') not in _OAUTH_PROVIDER_NAMES or section.get('client_credentials', 'false').lower() != 'false':
        return None
    try:
        token = json.loads(section.get('token', ''))
        if not all(isinstance(token.get(key), str) and token[key].strip() for key in ('access_token', 'refresh_token')):
            return None
        expiry = datetime.fromisoformat(token['expiry'].replace('Z', '+00:00'))
        return expiry if expiry.tzinfo is not None else None
    except (KeyError, AttributeError, TypeError, ValueError, OverflowError):
        return None


def _renew_oauth_token(binary, config, remote, expected, renewal, listings, *, force=False):
    from .server_connections import read_config, write_config

    provider_kind = expected['type']
    provider_name = _OAUTH_PROVIDER_NAMES[provider_kind]
    with TemporaryDirectory(prefix=f'{provider_kind}-renew-', dir=Path(config).parent) as directory:
        from .windows_native import protect_private_directory
        protect_private_directory(Path(directory))
        isolated = Path(directory) / 'rclone.conf'
        staged = expected
        if force:
            token = json.loads(expected['token'])
            staged = dict(expected, token=json.dumps(dict(token, expiry='1970-01-01T00:00:00Z')))
        write_config(isolated, remote, staged)
        # Use the existing rclone client and its configured OAuth settings.
        # About requests provider quota information instead of listing files.
        deadline = time.monotonic() + 75
        command = [binary, '--config', str(isolated), 'about', '--json', '--contimeout', '10s',
                   '--timeout', '70s', '--retries', '1', '--low-level-retries', '1', '--', remote + ':']
        error = None
        try:
            environment = {key: value for key, value in host_environment().items() if not key.upper().startswith('RCLONE_')}
            query(command, renewal.cancel, deadline, provider_kind=provider_kind, result_type=dict, environment=environment)
        except CloudError as failure:
            if failure.repair_login and not failure.retry_authorization:
                raise
            error = failure
        configuration = read_config(isolated, strict=True)
        updated = dict(configuration[remote]) if configuration.has_section(remote) else {}
        if dict(updated, token=expected['token']) != expected:
            raise CloudAccountCheckError(f'{provider_name}-Kontokonfiguration konnte nicht bestätigt werden. / '
                                         f'Could not verify the {provider_name} account configuration.', True)
        expires = _oauth_expiry(updated)
        if updated.get('token') == staged.get('token') or expires is None or expires <= datetime.now(timezone.utc):
            raise error or CloudError(f'{provider_name}-Anmeldung konnte nicht erneuert werden. Ordner erneut laden. / '
                                      f'Could not renew {provider_name} sign-in. Reload the folder.', True)
        replaced = dict(expected, token=updated['token'])
        _save_oauth_renewal(config, remote, expected, replaced, renewal.cancel,
                            configuration_access=listings.configuration_access)


def _save_oauth_renewal(config, remote, expected, replaced, cancel, *, configuration_access=None):
    from .cloud_binding import CloudBindingChanged, check, renewing
    from .server_connections import read_config, write_config

    # A provider may already have rotated the grant. Retry only local persistence.
    # Listing reads already hold the configuration lock. Background renewal acquires it here.
    delays = iter((.15, .4, 1, 2, 4)) if os.name == 'nt' else iter(())
    deadline = time.monotonic() + 10
    profile = dict(id=remote, kind=expected['type'])
    provider_name = _OAUTH_PROVIDER_NAMES[profile['kind']]
    changed = (CloudAccountCheckError(f'{provider_name}-Konto wurde geändert. Ordner erneut laden. / '
                                     f'{provider_name} account changed. Reload the folder.', True)
               if configuration_access else CloudBindingChanged())
    attempted = False
    while True:
        try:
            access = configuration_access(config, cancel, deadline) if configuration_access else nullcontext()
            with access:
                configuration = read_config(config, strict=True)
                current = dict(configuration[remote]) if configuration.has_section(remote) else None
                if cancel.is_set():
                    raise RuntimeError('Abgebrochen / Cancelled')
                if attempted and current == replaced:
                    # The token may already be saved while the binding update is still pending.
                    check(config, profile, snapshot=replaced)
                    return
                if current != expected:
                    raise changed
                if os.name == 'nt':
                    attempted = True
                    with renewing(config, remote, expected, replaced):
                        write_config(config, remote, replaced)
                        saved = read_config(config, strict=True)
                        if not saved.has_section(remote) or dict(saved[remote]) != replaced:
                            raise changed
                else:
                    write_config(config, remote, replaced)
                return
        except OSError as error:
            if os.name != 'nt' or getattr(error, 'winerror', None) not in (5, 32, 33):
                raise
            delay = next(delays, None)
            if delay is None or time.monotonic() + delay >= deadline:
                raise CloudError('Cloud-Anmeldung konnte vorübergehend nicht gespeichert werden. Ordner erneut laden. / '
                                 'Could not save cloud sign-in temporarily. Reload the folder.', True) from None
            if cancel.wait(delay):
                raise RuntimeError('Abgebrochen / Cancelled') from None


def _read_saved_oauth_listing(command, config, remote, expected, read, verify_account, cancel):
    from .server_connections import read_config, write_config
    from .windows_native import protect_private_directory

    def renewable_value(section):
        try:
            token = json.loads(section.get('token', ''))
        except (TypeError, ValueError):
            return None
        return token if (isinstance(token, dict) and all(
            isinstance(token.get(key), str) and token[key].strip()
            for key in ('access_token', 'refresh_token'))) else None

    if not expected or expected.get('client_credentials', 'false').lower() != 'false':
        return read(command)
    initial = renewable_value(expected)
    if initial is None:
        return read(command)

    # A managed account's refresh grant may rotate before the file API replies.
    # A failed listing can still have consumed a single-use refresh grant.
    with TemporaryDirectory(prefix='cloud-listing-', dir=Path(config).parent) as directory:
        staged = Path(directory) / 'rclone.conf'
        protect_private_directory(staged.parent)
        write_config(staged, remote, expected)
        failure = None
        try:
            rows = read([command[0], '--config', str(staged), *command[3:]])
        except CloudError as error:
            if not (error.retryable or error.retry_authorization):
                raise
            failure = error
        if cancel.is_set():
            raise RuntimeError('Abgebrochen / Cancelled')
        config_data = read_config(staged, strict=True)
        renewed = dict(config_data[remote]) if config_data.has_section(remote) else {}
        token = renewable_value(renewed)
        if token is None or dict(renewed, token=expected['token']) != expected:
            if failure is not None:
                raise failure
            raise CloudError('Cloud-Anmeldung konnte vorübergehend nicht erneuert werden. Ordner erneut laden. / '
                             'Could not renew the cloud sign-in temporarily. Reload the folder.', True)
        if token != initial:
            if failure is not None:
                try:
                    expiry = datetime.fromisoformat(token['expiry'].replace('Z', '+00:00'))
                    if expiry <= datetime.now(timezone.utc):
                        raise ValueError()
                except (AttributeError, KeyError, TypeError, ValueError):
                    raise failure from None
            verify_account()
            _save_oauth_renewal(config, remote, expected, renewed, cancel)
            if failure is not None and failure.retry_authorization:
                raise CloudError(_RENEWED_LISTING_UNAVAILABLE, True) from None
        if failure is not None:
            raise failure
        return rows


def _retry_oauth_listing(command, config, remote, provider_kind, expected, cancel, deadline, rejection):
    from .server_connections import read_config, write_config
    from .windows_native import protect_private_directory

    try:
        token = json.loads(expected.get('token', '{}'))
        refresh = token['refresh_token']
    except (ValueError, TypeError, KeyError):
        raise rejection from None
    if (provider_kind not in ('drive', 'dropbox') or expected.get('type') != provider_kind
            or not isinstance(refresh, str) or not refresh):
        raise rejection
    # Force the bearer to expire in a private copy. The provider can rotate its
    # refresh grant even if the following file-list request fails temporarily.
    with TemporaryDirectory(prefix=f'{provider_kind}-renew-', dir=Path(config).parent) as directory:
        staged = Path(directory) / 'rclone.conf'
        protect_private_directory(staged.parent)
        write_config(staged, remote, dict(expected, token=json.dumps(dict(token, expiry='1970-01-01T00:00:00Z'))))
        failure = None
        try:
            rows = query([command[0], '--config', str(staged), *command[3:]], cancel, deadline,
                         provider_kind=provider_kind)
        except CloudError as error:
            if not (error.retryable or error.retry_authorization):
                raise
            failure = error
        try:
            section = dict(read_config(staged, strict=True)[remote])
            if dict(section, token=expected['token']) != expected:
                raise ValueError()
            fresh = json.loads(section['token'])
            expiry = datetime.fromisoformat(fresh['expiry'].replace('Z', '+00:00'))
            if (expiry <= datetime.now(timezone.utc) or not isinstance(fresh['access_token'], str)
                    or not fresh['access_token'].strip()):
                raise ValueError()
            # Omission preserves an existing grant. An explicit blank in a failed
            # renewal is incomplete and must not replace the on-disk session.
            fresh_refresh = fresh.get('refresh_token', refresh) if os.name == 'nt' else (fresh.get('refresh_token') or refresh)
            if not isinstance(fresh_refresh, str) or not fresh_refresh.strip():
                raise ValueError()
        except (ValueError, TypeError, KeyError, AttributeError):
            if failure is not None and failure.retry_authorization:
                raise CloudError(_RENEWED_LISTING_UNAVAILABLE, True) from None
            raise (failure or rejection) from None
        fresh['refresh_token'] = fresh_refresh
        updated = dict(expected, token=json.dumps(fresh))
        _save_oauth_renewal(config, remote, expected, updated, cancel)
        if failure is not None:
            if failure.retry_authorization:
                raise CloudError(_RENEWED_LISTING_UNAVAILABLE, True) from None
            raise failure
        return rows



_TEXT_LOG_PREFIX = re.compile(r'^\d{4}[-/]\d{2}[-/]\d{2}[ T]\S+\s+(ERROR|NOTICE|CRITICAL)\s*:\s*')
_QUOTED_TEXT = re.compile(r""""(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'""")
_JSON_ERROR_CODE = re.compile(r'(?<!\\)"(?:error|code|\.tag)"\s*:\s*"([a-z_]+)"', re.IGNORECASE)
_QUOTED_OAUTH_ERROR = re.compile(
    r'(?:^|:\s+)oauth2:\s+"(invalid_grant|temporarily_unavailable)"(?=$|[\s:])', re.IGNORECASE)
_UNAUTHORIZED_STATUS = re.compile(
    r'^401(?:[ \t]+unauthorized)?(?=$|[:,]|[ \t]*$|[ \t]+\{)'
    r'|:[ \t]*401[ \t]+unauthorized[ \t]*$'
    r'|\b(?:http(?:\s+(?:error|status(?:\s+code)?))?|status(?:\s+code)?|googleapi:\s*error)'
    r'\s*:?\s*401(?=$|[\s:,])', re.MULTILINE)
_SERVICE_UNAVAILABLE_STATUS = re.compile(
    r'^503(?=$|[\s:,])|(?:^|:\s*)service(?:notavailable|unavailable)(?=\s*:|$)'
    r'|\bhttp(?:\s+(?:error|status(?:\s+code)?))?\s*:?\s*503(?=$|[\s:,])', re.MULTILINE)
_PROXY_AUTH_STATUS = re.compile(r'\bproxy authentication required\b|\bproxyconnect tcp:\s*407\b')
_TRANSPORT_EOF = re.compile(r'(?:^|:\s+)(?:unexpected\s+)?eof\s*$', re.MULTILINE)
_AUTH_REASON = re.compile(
    r"(?:^|:\s*)(?:invalid_grant|invalid_access_token|expired_access_token|invalidauthenticationtoken|"
    r"token expired|couldn't decrypt password|invalid credentials|invalid session)(?=$|[\s:,]|/$)"
    r"|(?:^|:\s*)unauthorized(?=$|[:,]|\s*$)", re.MULTILINE)
_ICLOUD_UPLOAD_STATUS = re.compile(r'(?:^|:\s+)HTTP error (413|429)\b')
_CLOUD_STORAGE_FULL = ('Cloud-Speicher voll. Speicherplatz freigeben und erneut versuchen. / '
                       'Cloud storage is full. Free some space and try again.')
_CLOUD_ACCESS_DENIED = ('Cloud-Zugriff verweigert. Freigabe und Berechtigungen prüfen. / '
                        'Cloud access denied')
_UPLOAD_HTTP_STATUS = re.compile(r'\b(?:http(?:\s+error)?|status\s+code)\s*:?\s*(403|507)(?=$|[\s:,])')
_CLOUD_RATE_LIMIT = ('Cloud-Dienst begrenzt gerade die Anfragen. Bitte kurz warten und erneut laden. / '
                     'Provider rate limit; retry shortly')


def icloud_upload_error(diagnostic):
    """Interpret an iCloud upload rejection without returning its response body."""
    status = _ICLOUD_UPLOAD_STATUS.search(diagnostic)
    if not status:
        return None
    if status[1] == '429':
        return CloudError(_CLOUD_RATE_LIMIT, True)
    _, separator, body = diagnostic[status.end():].partition('returned body:')
    if not separator:
        return None
    try:
        payload, _ = json.JSONDecoder().raw_decode(body.lstrip())
        if isinstance(payload, str):
            payload = json.loads(payload)
    except (ValueError, RecursionError):
        return None
    if isinstance(payload, dict) and any(payload.get(key) == 'QUOTA_EXCEEDED'
                                         for key in ('error_code', 'serverErrorCode')):
        return CloudError(_CLOUD_STORAGE_FULL)
    return None


def provider_messages(stderr, *, provider_kind=None):
    messages = []
    for line in stderr.splitlines():
        line = line.strip()
        if line.startswith('{'):
            try:
                record = json.loads(line)
            except ValueError:
                record = None
            if isinstance(record, dict) and 'level' in record and isinstance(record.get('msg'), str):
                if record['level'] not in ('error', 'warning', 'notice', 'critical', 'fatal'):
                    continue
                # rclone keeps the affected object name separate from the diagnostic.
                line = record['msg']
        elif prefix := _TEXT_LOG_PREFIX.match(line):
            line = line[prefix.end():]
            if prefix[1] == 'ERROR':
                _, separator, diagnostic = line.partition(': ')
                if separator:
                    line = diagnostic
        messages.extend(_JSON_ERROR_CODE.findall(line))
        # Go's OAuth client sometimes logs just a quoted error code, with no JSON body.
        messages.extend(_QUOTED_OAUTH_ERROR.findall(line))
        messages.append(_QUOTED_TEXT.sub(' ', line))
        if provider_kind == 'iclouddrive':
            prefix, separator, body = line.partition(' returned body: ')
            if separator and re.search(r'\bHTTP error 421\b', _QUOTED_TEXT.sub(' ', prefix), re.IGNORECASE):
                try:
                    # rclone embeds Apple's structured error as a quoted JSON string.
                    apple_error = json.loads(json.JSONDecoder().raw_decode(body)[0])
                except (TypeError, ValueError):
                    continue
                if isinstance(apple_error, dict) and str(apple_error.get('reason', '')).casefold() == 'invalid global session':
                    messages.append('invalid global session')
    return '\n'.join(messages).lower()


_DROPBOX_REFRESH_REJECTION = re.compile(
    r'(?:^|:\s*)(?:invalid_refresh_token|expired_refresh_token)(?=$|[\s:,/])', re.MULTILINE)
_DROPBOX_ACCESS_REJECTION = re.compile(r'(?:^|:\s*)invalid_access_token(?=$|[\s:,/])', re.MULTILINE)


def upload_rejection(stderr):
    value = provider_messages(stderr)
    status = _UPLOAD_HTTP_STATUS.search(value)
    if status:
        return CloudError(_CLOUD_STORAGE_FULL if status[1] == '507' else _CLOUD_ACCESS_DENIED)
    if any(marker in value for marker in ('insufficient storage', 'insufficient_space', 'storage quota exceeded')):
        return CloudError(_CLOUD_STORAGE_FULL)
    if 'access denied' in value or 'permission denied' in value:
        return CloudError(_CLOUD_ACCESS_DENIED)
    return None


def provider_error(stderr, *, provider_kind=None):
    # Only classify stderr: never display provider output or credential fragments.
    value = provider_messages(stderr, provider_kind=provider_kind)
    if (provider_kind == 'iclouddrive' or (provider_kind is None and '421' in value)) and icloud_session_expired(value):
        return CloudError(icloud_session_message(), repair_login=True)
    if provider_kind == 'iclouddrive' and icloud_web_approval_required(value):
        return CloudError(icloud_web_approval_message(), repair_login=True)
    if 'onedrive listing item has an unverified parent' in value:
        return CloudError('OneDrive hat Einträge aus einem anderen oder nicht bestätigten Ordner geliefert. '
                          'Ordner erneut laden. / OneDrive returned entries from another or unverified folder. Reload the folder.')
    if 'defaultperminuteperproject' in value:
        return GoogleProjectQuotaError('Google-Anfragelimit der gemeinsamen Anwendung erreicht. Unter Einstellungen → Online-Orte '
                          'eine eigene Google-Client-ID verwenden und erneut anmelden. Bitte mindestens eine Minute warten. / '
                          'Google application quota exceeded; configure your own Google client ID and sign in again.', True, 60)
    if _PROXY_AUTH_STATUS.search(value):
        return CloudError('Proxy-Anmeldedaten prüfen und erneut laden. / Check the proxy credentials and reload.')
    if any(term in value for term in ('x509:', 'tls: failed to verify certificate', 'certificate verify failed')):
        return CloudError('TLS-Zertifikat konnte nicht geprüft werden. Verbindung prüfen und erneut laden. / '
                          'Could not verify the TLS certificate. Check the connection and reload.')
    unauthorized_status = _UNAUTHORIZED_STATUS.search(value)
    dropbox_refresh_rejected = provider_kind == 'dropbox' and _DROPBOX_REFRESH_REJECTION.search(value)
    dropbox_access_rejected = provider_kind == 'dropbox' and _DROPBOX_ACCESS_REJECTION.search(value)
    if unauthorized_status or _AUTH_REASON.search(value) or dropbox_access_rejected or dropbox_refresh_rejected:
        renewable = ('invalid_grant' not in value and not dropbox_refresh_rejected
                     and (bool(unauthorized_status or dropbox_access_rejected) or any(term in value for term in
                          ('token expired', 'expired_access_token', 'invalidauthenticationtoken'))))
        return CloudAuthenticationError('Cloud-Anmeldung abgelaufen oder ungültig. Unter Einstellungen → Online-Orte erneut anmelden. / Sign in again',
                                        repair_login=True, retry_authorization=renewable)
    if any(term in value for term in ('insufficient storage', 'storage quota exceeded', 'storagequotaexceeded', 'insufficient_space')):
        return CloudError(_CLOUD_STORAGE_FULL)
    if any(term in value for term in ('ratelimitexceeded', 'rate_limit_exceeded', 'userratelimitexceeded',
                                      'quota exceeded', '429', 'too many requests')):
        return CloudError(_CLOUD_RATE_LIMIT, True)
    if 'permission denied' in value or 'access denied' in value:
        return CloudError(_CLOUD_ACCESS_DENIED)
    # Windows rclone reports refused TCP connections with the Winsock
    # ConnectEx diagnostic instead of the Unix 'connection refused' text.
    windows_refused = (os.name == 'nt' and 'connectex:' in value
                       and ('target machine actively refused' in value
                            or 'verbindung aktiv verweigerte' in value))
    if (windows_refused or 'temporarily_unavailable' in value.splitlines() or _SERVICE_UNAVAILABLE_STATUS.search(value)
            or _TRANSPORT_EOF.search(value) or any(term in value for term in (
                                      'timeout', 'timed out', 'temporary failure', 'connection reset',
                                      'connection refused', 'network is unreachable', 'no such host',
                                      'server error', '503 service', 'bad gateway', '504 gateway', '500 internal'))):
        return CloudError('Cloud-Verbindung vorübergehend unterbrochen. Erneut laden. / Temporary cloud connection error', True)
    return CloudError('Cloud-Ordner nicht erreichbar. Verbindung und Zugriffsrechte prüfen. / Cloud folder unavailable')


def query(command, cancel, deadline, *, environment=None, provider_kind=None, guard=None, result_type=list,
          optional_feature=False):
    if cancel.is_set():
        raise RuntimeError('Abgebrochen / Cancelled')
    if time.monotonic() >= deadline:
        raise CloudRequestTimeout('Cloud antwortet nicht rechtzeitig. Erneut laden oder Verbindung prüfen. / Cloud request timed out', True)
    env = dict(host_environment() if environment is None else environment, RCLONE_USE_JSON_LOG='true')
    with (guard if guard is not None else nullcontext()), subprocess.Popen(
                          command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE, encoding='utf-8',
                          env=env) as process:
        try:
            while True:
                if cancel.is_set():
                    raise RuntimeError('Abgebrochen / Cancelled')
                if time.monotonic() >= deadline:
                    raise CloudRequestTimeout('Cloud antwortet nicht rechtzeitig. Erneut laden oder Verbindung prüfen. / Cloud request timed out', True)
                try:
                    output, error = process.communicate(timeout=min(.1, max(.001, deadline - time.monotonic())))
                    break
                except subprocess.TimeoutExpired:
                    continue
            if process.returncode:
                if optional_feature and any(message in error.casefold() for message in
                        ("doesn't support about", 'does not support about', "doesn't support userinfo",
                         'does not support userinfo', 'does not support the userinfo feature',
                         'userinfo not supported')):
                    return {}
                raise provider_error(error, provider_kind=provider_kind)
            try:
                rows = json.loads(output)
                if not isinstance(rows, result_type) or (result_type is list and not all(isinstance(row, dict) for row in rows)):
                    raise ValueError('Invalid listing')
            except (ValueError, TypeError):
                raise CloudError('Ungültige Antwort vom Cloud-Dienst. Erneut laden. / Invalid cloud response') from None
            return rows
        finally:
            if process.poll() is None:
                process.kill()
                process.communicate()


def cloud_directory_size(binary, config_path, remote, cancel, *, provider_kind, deadline=None,
                         read_folder=None, progress=None, onedrive_owner=''):
    """Count provider descendants without touching the mounted filesystem."""
    deadline = time.monotonic() + 10 if deadline is None else deadline
    prefix = [binary, '--config', str(config_path), 'lsjson']
    if provider_kind == 'drive':
        prefix.append('--drive-skip-shortcuts')
    prefix += ['--no-mimetype',
              '--contimeout', '5s', '--timeout', '10s', '--retries', '1', '--low-level-retries', '1', '--']
    result = dict(bytes=0, files=0, directories=0, errors=0, complete=True)
    read = query if read_folder is None else read_folder
    pending = [remote]
    scanned = 0
    while pending:
        if time.monotonic() >= deadline:
            return dict(result, complete=False, timed_out=True)
        if scanned >= 100000:
            return dict(result, complete=False)
        folder = pending.pop()
        try:
            rows = read([*prefix, folder], cancel, deadline)
        except CloudRequestTimeout:
            if folder == remote:
                raise
            return dict(result, complete=False, timed_out=True)
        except CloudError:
            if folder == remote:
                raise
            result['errors'] += 1
            continue
        for row in rows:
            if cancel.is_set():
                raise RuntimeError('Abgebrochen / Cancelled')
            if time.monotonic() >= deadline:
                return dict(result, complete=False, timed_out=True)
            if scanned >= 100000:
                return dict(result, complete=False)
            scanned += 1
            if onedrive_owner:
                identifier = row.get('ID')
                if not isinstance(identifier, str) or not identifier:
                    result['errors'] += 1
                    continue
                drive, separator, item = identifier.partition('#')
                # rclone identifies a shared OneDrive item by its owning drive and item ID.
                if separator and (not drive or not item):
                    result['errors'] += 1
                    continue
                if separator and drive != onedrive_owner:
                    continue
            name, directory, size = row.get('Name'), row.get('IsDir'), row.get('Size')
            if (not isinstance(name, str) or name in ('', '.', '..') or any(char in name for char in '/\\\x00')
                    or not isinstance(directory, bool) or (not directory and (type(size) is not int or size < 0))):
                result['errors'] += 1
                continue
            if directory:
                result['directories'] += 1
                separator = '/' if folder.partition(':')[2] and not folder.endswith('/') else ''
                pending.append(folder + separator + name)
            else:
                result['files'] += 1
                result['bytes'] += size
        if progress is not None:
            progress(dict(result))
    result['complete'] = not result['errors']
    return result


class _ListingWaiters:
    """Share a transport while at least one pending read still needs it."""

    def __init__(self, lock):
        self.lock = lock
        self.serial = threading.Lock()
        self.requests = {}
        self.account_failure = None
        self.authorization_failure = None
        self.account_deadline = None
        self.provider_deadline = None
        self.renewing = False
        self.renewal_timeout = None

    def _waiting(self):
        with self.lock:
            return next((cancel for cancel in self.requests.values() if not cancel.is_set()), None)

    def is_set(self):
        return self._waiting() is None

    def wait(self, timeout):
        deadline = time.monotonic() + timeout
        while (cancel := self._waiting()) is not None:
            remaining = deadline - time.monotonic()
            if remaining <= 0 or not cancel.wait(remaining):
                return self.is_set()
        return True


class CloudListings:
    def __init__(self):
        self.lock = threading.Lock()
        self.waiters = {}
        self.configuration_locks = WeakValueDictionary()
        self.cache = OrderedDict()
        self.cooldowns = {}
        self.revision = 0
        self.request_serial = 0
        self.completed_requests = {}
        self.retired = False
        self.renewals = {}

    def retire(self):
        """Cancel this session's requests before opening a new listing session."""
        with self.lock:
            self.retired = True
            for waiters in self.waiters.values():
                for cancel in waiters.requests.values():
                    cancel.set()
            for renewal in self.renewals.values():
                renewal.cancel.set()

    def renewals_pending(self):
        with self.lock:
            return bool(self.renewals)

    def renew_oauth(self, binary, config, remote, waiters, deadline, *, provider_kind, rejected=None):
        from .server_connections import read_config

        provider_name = _OAUTH_PROVIDER_NAMES[provider_kind]
        key = (os.path.normcase(os.path.abspath(config)), remote)
        with self.lock:
            if self.retired:
                raise RuntimeError('Abgebrochen / Cancelled')
            renewal = self.renewals.get(key)
            if renewal is None:
                profiles = read_config(config, strict=True)
                if not profiles.has_section(remote):
                    return False
                expected = dict(profiles[remote])
                expires = _oauth_expiry(expected)
                if expected.get('type') != provider_kind or expires is None:
                    return False
                now = datetime.now(timezone.utc)
                if rejected is None and expires > now + timedelta(seconds=15):
                    return False
                if rejected is not None and expected != rejected:
                    return False
                # rclone can still accept a bearer in our pre-mount renewal window.
                force_refresh = rejected is not None or expires > now
                renewal = self.renewals[key] = _TokenRenewal()

                def work():
                    try:
                        _renew_oauth_token(binary, config, remote, expected, renewal, self, force=force_refresh)
                    except CloudError as error:
                        renewal.error = error
                    except Exception:
                        if not renewal.cancel.is_set():
                            renewal.error = CloudError(f'{provider_name}-Anmeldung konnte nicht erneuert werden. / '
                                                       f'Could not renew {provider_name} sign-in.', True)
                    finally:
                        with self.lock:
                            self.renewals.pop(key, None)
                            renewal.finished.set()

                threading.Thread(target=work, daemon=True).start()
        while not waiters.is_set():
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise CloudRequestTimeout(f'{provider_name}-Anmeldung wird noch erneuert. Ordner erneut laden. / '
                                          f'{provider_name} sign-in is still being renewed. Reload the folder.', True)
            if renewal.finished.wait(min(.05, remaining)):
                if waiters.is_set():
                    break
                if renewal.error is not None:
                    raise renewal.error
                return True
        raise RuntimeError('Abgebrochen / Cancelled')

    def invalidate(self):
        """File mutations invalidate fallback lists and any older in-flight result."""
        with self.lock:
            self.revision += 1
            self.cache.clear()
            self.cooldowns.clear()

    def read(self, key, command, cancel, timeout=LISTING_TIMEOUT, *, configuration=None, account_identity=None,
             prepare=None, oauth_remote=None, onedrive_remote=None):
        deadline = time.monotonic() + timeout
        with self.lock:
            if self.retired:
                raise RuntimeError('Abgebrochen / Cancelled')
            self.request_serial += 1
            request_id = self.request_serial
            waiters = self.waiters.get(key)
            if waiters is None:
                waiters = self.waiters[key] = _ListingWaiters(self.lock)
            waiters.requests[request_id] = cancel
        try:
            while not waiters.serial.acquire(timeout=.05):
                if cancel.is_set():
                    raise RuntimeError('Abgebrochen / Cancelled')
                with self.lock:
                    failure = waiters.account_failure
                    account_deadline = waiters.account_deadline
                    provider_deadline = waiters.provider_deadline
                    renewing = waiters.renewing
                    renewal_timeout = waiters.renewal_timeout
                    fallback = self.cache.get(key) if renewal_timeout else None
                    cooldown = self.cooldowns.get(key) if renewal_timeout else None
                if renewal_timeout and request_id <= renewal_timeout[0]:
                    return self.stale(fallback, CloudRequestTimeout(renewal_timeout[1], True),
                                      cooldown[0] if cooldown else None)
                if failure and request_id <= failure[0]:
                    raise CloudAccountCheckError(failure[1], True)
                if not renewing and time.monotonic() >= (account_deadline or provider_deadline or deadline):
                    if account_deadline is not None:
                        raise account_check_timeout()
                    raise CloudError('Cloud-Abfrage wartet zu lange. Erneut laden. / Cloud query timed out', True)
            try:
                if cancel.is_set():
                    raise RuntimeError('Abgebrochen / Cancelled')
                if waiters.account_failure and request_id <= waiters.account_failure[0]:
                    raise CloudAccountCheckError(waiters.account_failure[1], True)
                failure = waiters.authorization_failure
                if failure and request_id <= failure[0]:
                    _, message, repair_login = failure
                    raise CloudAuthenticationError(message, repair_login=repair_login)
                try:
                    rows = self._read(key, command, waiters, deadline, request_id, configuration, account_identity,
                                      timeout, prepare, oauth_remote, onedrive_remote)
                except CloudAuthenticationError as error:
                    if cancel.is_set():
                        raise RuntimeError('Abgebrochen / Cancelled') from None
                    # Share a final rejection with already queued readers of this folder.
                    # A reload following repair always makes a fresh provider request.
                    with self.lock:
                        waiters.authorization_failure = (max(waiters.requests), str(error), error.repair_login)
                    raise
                except CloudAccountCheckError as error:
                    with self.lock:
                        waiters.account_failure = (max(waiters.requests), str(error))
                        self.cache.pop(key, None)
                        self.cooldowns.pop(key, None)
                    raise
                except CloudError:
                    if cancel.is_set():
                        raise RuntimeError('Abgebrochen / Cancelled') from None
                    raise
                if cancel.is_set():
                    raise RuntimeError('Abgebrochen / Cancelled')
                return rows
            finally:
                with self.lock:
                    waiters.account_deadline = None
                    waiters.provider_deadline = None
                    waiters.renewing = False
                waiters.serial.release()
        finally:
            with self.lock:
                del waiters.requests[request_id]
                if not waiters.requests:
                    del self.waiters[key]

    @contextmanager
    def configuration_access(self, configuration, waiters, deadline):
        if configuration is None:
            yield
            return
        key = os.path.normcase(os.path.abspath(configuration))
        with self.lock:
            gate = self.configuration_locks.get(key)
            if gate is None:
                gate = self.configuration_locks[key] = threading.Lock()
        # Distinct folder reads can both refresh credentials in the same file.
        while True:
            if waiters.is_set():
                raise RuntimeError('Abgebrochen / Cancelled')
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise CloudError('Cloud-Konfiguration ist belegt. Ordner erneut laden. / '
                                 'Cloud configuration is busy. Reload the folder.', True)
            if gate.acquire(timeout=min(.05, remaining)):
                break
        try:
            yield
        finally:
            gate.release()

    def _read(self, key, command, waiters, deadline, request_id, configuration, account_identity, timeout,
              prepare, oauth_remote, onedrive_remote):
        now = time.monotonic()
        with self.lock:
            cached = self.cache.get(key)
            cooldown = self.cooldowns.get(key)
            completed_request = self.completed_requests.get(key, 0)
        # Repeated pane requests share one query; never present old data silently.
        def account():
            if account_identity is None:
                return None
            account_deadline = time.monotonic() + timeout
            waiters.account_deadline = account_deadline
            return read_account_identity(account_identity, waiters, account_deadline)

        bound_account = account()
        if cached and cached.account != bound_account:
            with self.lock:
                self.cache.pop(key, None)
                self.cooldowns.pop(key, None)
            cached = cooldown = None
        if cached and completed_request >= request_id and not cooldown:
            return CloudRows(cached.rows)
        if cooldown and now < cooldown[0]:
            return self.stale(cached, cooldown[1], cooldown[0])

        def verify_account():
            if account() != bound_account:
                raise CloudAccountCheckError('Cloud-Konto wurde geändert. Ordner erneut laden. / '
                                             'Cloud account changed. Reload the folder.', True)

        if account_identity is not None:
            deadline = time.monotonic() + timeout
            waiters.provider_deadline = deadline
            waiters.account_deadline = None
        if prepare is not None:
            with self.lock:
                waiters.renewing = True
            try:
                renewed = prepare(waiters, deadline)
            except CloudError as error:
                retry_at = time.monotonic() + error.cooldown
                if isinstance(error, CloudAccountCheckError):
                    raise
                with self.lock:
                    if not error.retryable:
                        self.cache.pop(key, None)
                        self.cooldowns.pop(key, None)
                    else:
                        self.cooldowns[key] = (retry_at, error)
                        if isinstance(error, CloudRequestTimeout):
                            waiters.renewal_timeout = (max(waiters.requests), str(error))
                if error.retryable:
                    return self.stale(cached, error, retry_at)
                raise
            if renewed:
                bound_account = account()
            with self.lock:
                waiters.account_deadline = None
                waiters.renewing = False
        retried_authorization = False
        renewal_remote = oauth_remote or onedrive_remote
        provider_kind = key[0] if isinstance(key, tuple) and key else None

        def read_listing(expected, *, kind=None):
            def read(arguments):
                if kind is not None:
                    return query(arguments, waiters, deadline, provider_kind=kind)
                return query(arguments, waiters, deadline)

            if renewal_remote and configuration is not None:
                return _read_saved_oauth_listing(command, configuration, renewal_remote, expected, read,
                                                 verify_account, waiters)
            return read(command)

        def configured_oauth():
            if not renewal_remote or configuration is None:
                return None
            from .server_connections import read_config

            profile = read_config(configuration)
            return dict(profile[renewal_remote]) if profile.has_section(renewal_remote) else None

        for attempt in range(3):
            with self.lock:
                revision = self.revision
            try:
                rejected_onedrive = None
                with self.configuration_access(configuration, waiters, deadline):
                    expected = configured_oauth()
                    try:
                        kind = provider_kind if provider_kind == 'iclouddrive' or (
                            provider_kind == 'dropbox' and oauth_remote) else None
                        rows = read_listing(expected, kind=kind)
                    except CloudAuthenticationError as error:
                        if retried_authorization or expected is None or not error.retry_authorization or waiters.is_set():
                            raise
                        retried_authorization = True
                        verify_account()
                        if oauth_remote:
                            rows = _retry_oauth_listing(command, configuration, oauth_remote, provider_kind, expected,
                                                        waiters, deadline, error)
                        else:
                            rejected_onedrive = expected
                if rejected_onedrive is not None:
                    # Renewal commits under the configuration lock, so release the rejected read's lock first.
                    with self.lock:
                        waiters.renewing = True
                    try:
                        prepare(waiters, deadline, rejected_onedrive)
                    finally:
                        with self.lock:
                            waiters.account_deadline = None
                            waiters.renewing = False
                    verify_account()
                    with self.configuration_access(configuration, waiters, deadline):
                        rows = read_listing(configured_oauth(), kind='onedrive')
            except CloudError as error:
                # OneDrive may reject a cached bearer while rclone is renewing the session.
                # A fresh read sees the latest private config; never retry a write or revocation.
                if provider_kind == 'onedrive' and error.retry_authorization:
                    if not retried_authorization and attempt < 2 and not waiters.is_set() and time.monotonic() < deadline:
                        retried_authorization = True
                        continue
                    with self.lock:
                        self.cache.pop(key, None)
                        self.cooldowns.pop(key, None)
                    raise CloudError('OneDrive hat die Sitzung vorübergehend abgewiesen. Die Anmeldung bleibt '
                                     'gespeichert. Ordner erneut laden. / OneDrive temporarily rejected the '
                                     'session. Your sign-in is still saved. Reload the folder.', True) from None
                if not error.retryable:
                    with self.lock:
                        self.cache.pop(key, None)
                        self.cooldowns.pop(key, None)
                    raise
                with self.lock:
                    cached = self.cache.get(key)
                # The forced renewal already retried a rejected bearer. Return the
                # temporary error so the next retry can start a new authorization attempt.
                if ((oauth_remote and retried_authorization) or error.cooldown > 10
                        or (cached and time.monotonic() < cached.expires_at)):
                    verify_account()
                    retry_at = time.monotonic() + error.cooldown
                    with self.lock:
                        self.cooldowns[key] = (retry_at, error)
                    return self.stale(cached, error, retry_at)
                remaining = deadline - time.monotonic()
                if attempt == 2 or remaining <= 2 ** (attempt + 1):
                    with self.lock:
                        self.cooldowns[key] = (time.monotonic() + error.cooldown, error)
                    raise
                if waiters.wait(min(2 ** (attempt + 1), remaining)):
                    raise RuntimeError('Abgebrochen / Cancelled')
            else:
                verify_account()
                with self.lock:
                    if revision != self.revision:
                        continue
                    self.cache[key] = _CachedListing(time.monotonic() + _CACHE_LIFETIME, rows,
                                                     datetime.now().astimezone(), bound_account)
                    self.completed_requests[key] = self.request_serial
                    self.cache.move_to_end(key)
                    self.cooldowns.pop(key, None)
                    while len(self.cache) > 32:
                        old, _ = self.cache.popitem(last=False)
                        self.cooldowns.pop(old, None)
                        self.completed_requests.pop(old, None)
                return CloudRows(rows)
        raise CloudError('Dateiliste während Dateiänderungen erneut laden / Reload listing after file changes', True)

    def stale(self, cached, error, retry_at=None):
        now = time.monotonic()
        if cached and now < cached.expires_at:
            age = int(_CACHE_LIFETIME - (cached.expires_at - now))
            checked = cached.checked_at.isoformat(sep=' ', timespec='seconds')
            warning = f'Gespeicherte Dateiliste / Cached listing · {checked} · {age} s alt · {error}'
            return CloudRows(cached.rows, warning, expires_at=cached.expires_at, retry_at=retry_at)
        raise error
