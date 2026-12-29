"""Bounded, read-only cloud queries with coalescing and an explicit stale cache."""
from collections import OrderedDict
from concurrent.futures import Future
import json
import re
import subprocess
import threading
import time
import weakref

from .desktop import host_environment
from . import provider_process


class CloudError(RuntimeError):
    def __init__(self, message, retryable=False, cooldown=10, *, authentication=False, access_rejected=False, retry_at=None):
        super().__init__(message)
        self.retryable = retryable
        self.cooldown = cooldown
        self.authentication = authentication
        self.access_rejected = access_rejected
        self.retry_at = retry_at

    def with_retry_at(self, deadline):
        return CloudError(str(self), self.retryable, self.cooldown, authentication=self.authentication,
                          access_rejected=self.access_rejected, retry_at=deadline)


LISTING_MAX_AGE = 300


class CloudRows(list):
    def __init__(self, rows, warning='', *, retry_at=None, expires_at=None, request_id=None):
        super().__init__(rows)
        self.warning = warning
        self.request_id = request_id
        self.retry_at = retry_at
        self.expires_at = expires_at


class ProviderNotice(CloudError):
    """A user-facing explanation built from a known provider error category."""


class GoogleRequestLimit(ProviderNotice):
    """The Drive request window must expire before testing the same login."""


def provider_error(stderr, *, kind=None):
    # Only classify stderr: never display provider output or credential fragments.
    value = stderr.lower()
    if re.search(r'(?:^|:\s*)(?:407\s+)?proxy authentication required(?:[.\s]|$)', value, re.MULTILINE):
        return ProviderNotice('Der Proxy verlangt eine Anmeldung. Prüfe die Proxy-Zugangsdaten. / '
                          'The proxy requires authentication. Check the proxy credentials.')
    if any(marker in value for marker in (
            'tls: failed to verify certificate', 'x509: certificate', 'certificate verify failed')):
        return ProviderNotice('Das TLS-Zertifikat konnte nicht geprüft werden. Prüfe den Servernamen und die Zertifikatskette. / '
                          'Could not verify the TLS certificate. Check the server name and certificate chain.')
    if kind == 'iclouddrive':
        import errno
        from .webdav_transfer_status import icloud_upload_errno
        number = icloud_upload_errno(stderr)
        if number == getattr(errno, 'EDQUOT', errno.ENOSPC):
            return ProviderNotice('Speicherplatz in iCloud reicht nicht aus. / Not enough iCloud storage.')
        if number == errno.EFBIG:
            return ProviderNotice('iCloud hat die Anfrage abgelehnt (HTTP 413). / iCloud rejected the request (HTTP 413).')
        from .cloud_config import ICloudLoginError
        apple = ICloudLoginError(stderr)
        if apple.key in ('icloud_error_expired', 'icloud_error_web_access'):
            return ProviderNotice(str(apple), authentication=True)
        if apple.key in ('icloud_error_network', 'icloud_error_unavailable', 'icloud_error_limit'):
            return ProviderNotice(str(apple), retryable=True, cooldown=apple.retry_seconds or 10)
    if 'defaultperminuteperproject' in value or (kind == 'drive' and any(
            term in value for term in ('ratelimitexceeded', 'rate_limit_exceeded', 'too many requests',
                                       'http 429', 'error 429', 'queries per minute'))):
        return GoogleRequestLimit('Google-Anfragelimit erreicht. Warte mindestens eine Minute und lade erneut. '
                          'Die Anmeldung bleibt gespeichert. / Google request limit reached. '
                          'Wait at least one minute and reload. Your sign-in is preserved.', True, 60)
    if kind in ('drive', 'onedrive') and any(term in value for term in (
            'no space left on device', 'read-only file system', 'input/output error', 'disk quota exceeded',
            'failed to save config', 'failed to write config')):
        return ProviderNotice('Online-Profil konnte nicht gespeichert werden. Speicher prüfen und erneut versuchen. / '
                          'Could not save the online profile. Check storage and retry.', True)
    graph_limit = kind == 'onedrive' and "couldn't list files: activitylimitreached:" in value
    if graph_limit or any(term in value for term in ('ratelimitexceeded', 'rate_limit_exceeded', 'userratelimitexceeded',
                                      'quota exceeded', '429', 'too many requests')):
        return ProviderNotice('Cloud-Dienst begrenzt gerade die Anfragen. Bitte kurz warten und erneut laden. / Provider rate limit; retry shortly', True)
    # rclone can report the Graph error code without the HTTP 503 status.
    graph_unavailable = kind == 'onedrive' and "couldn't list files: servicenotavailable:" in value
    if graph_unavailable or any(term in value for term in ('timeout', 'timed out', 'temporary failure', 'connection reset',
            'connection refused', 'network is unreachable', 'no such host', '": service unavailable',
                                      'server error', '503 service', '502 bad gateway', '504 gateway', '500 internal')):
        return ProviderNotice('Cloud-Verbindung vorübergehend unterbrochen. Erneut laden. / Temporary cloud connection error', True)
    pcloud_token_rejected = any(term in value for term in (
        "pcloud error: invalid 'access_token' provided. (2094)",
        "pcloud error: revoked 'access_token' provided",
    ))
    status = re.search(r'(?m)(?:^\s*|:\s+|\bhttp(?:/[\d.]+)?\s+)(?:401(?:\s+unauthorized\b|\s*$)|unauthorized\s*$)', value)
    google_unauthorized = kind == 'drive' and re.search(r'\bgoogleapi: error 401[:,]', value)
    # rclone may repeat the folder name before the diagnostic and in its path.
    diagnostic = re.sub(r'\berror\s*:\s*[^\n]+?: (?=failed to list\b)', '', value)
    oauth_error = re.search(r'(?<![\w/.-])(?:invalid_grant|invalid_access_token)\b(?![.-]\w)', diagnostic)
    # A Dropbox access token can be rejected while its refresh token still works.
    dropbox_access = kind == 'dropbox' and oauth_error and oauth_error.group() == 'invalid_access_token'
    if pcloud_token_rejected or oauth_error or any(term in value for term in (
            'invalid refresh token', 'refresh token expired', 'refresh token revoked',
            "token expired and there's no refresh token",
            "couldn't decrypt password", 'invalid credentials', 'invalid session')):
        return ProviderNotice('Cloud-Anmeldung abgelaufen oder ungültig. Unter Einstellungen → Verbindungen erneut anmelden. / Sign in again',
                          authentication=True, access_rejected=bool(google_unauthorized or dropbox_access))
    # A filename can occur in both the log prefix and the reported path.
    if re.search(r'\b403\s+(?:forbidden|permission denied)\b', value):
        return ProviderNotice('Zugriff verweigert. Zugriffsrechte prüfen. / Access denied. Check permissions.')
    # A rejected access token can still be renewed using the saved login.
    if status or google_unauthorized or any(term in value for term in (
            'invalidauthenticationtoken', 'token expired', 'expired_access_token')):
        return ProviderNotice('Cloud-Dienst akzeptiert den Zugriff gerade nicht. Erneut laden. / Cloud access temporarily rejected; retry.',
                          True, access_rejected=True)
    # A remote folder may itself be named EOF. Require the HTTP transport error context.
    if re.search(r'(?m)\b(?:get|post|head|put|patch|delete|propfind) "https?://[^"\r\n]+": (?:unexpected )?eof\s*$', value):
        return ProviderNotice('Cloud-Verbindung vorübergehend unterbrochen. Erneut laden. / Temporary cloud connection error', True)
    return ProviderNotice('Cloud-Ordner nicht erreichbar. Verbindung und Zugriffsrechte prüfen. / Cloud folder unavailable')


def query(command, cancel, deadline, *, environment=None, single_item=False, kind=None, recover_access=None):
    if cancel.is_set():
        raise RuntimeError('Abgebrochen / Cancelled')
    environment = host_environment() if environment is None else environment
    try:
        result = provider_process.run(command, environment=environment, deadline=deadline, cancel=cancel)
        if result is None:
            result = _direct_query(command, cancel, deadline, environment)
    except subprocess.TimeoutExpired:
        raise listing_timeout() from None
    if result.returncode:
        error = provider_error(result.stderr, kind=kind)
        if recover_access and error.access_rejected:
            return recover_access(cancel, deadline, error)
        raise error
    try:
        rows = json.loads(result.stdout)
        valid = (isinstance(rows, dict) if single_item else
                 isinstance(rows, list) and all(isinstance(row, dict) for row in rows))
        if not valid:
            raise ValueError('Invalid provider response')
    except (ValueError, TypeError):
        raise CloudError('Ungültige Antwort vom Cloud-Dienst. Erneut laden. / Invalid cloud response') from None
    return rows


def _direct_query(command, cancel, deadline, environment):
    with subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE, text=True, env=environment) as process:
        try:
            while not cancel.is_set():
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise subprocess.TimeoutExpired(command, 0)
                try:
                    output, error = process.communicate(timeout=min(.1, remaining))
                except subprocess.TimeoutExpired:
                    continue
                return subprocess.CompletedProcess(command, process.returncode, output, error)
            raise RuntimeError('Abgebrochen / Cancelled')
        finally:
            if process.poll() is None:
                process.kill()
                process.communicate()


def connection_changed():
    return CloudError('Cloud-Verbindung hat sich beim Laden geändert. Erneut laden. / Cloud connection changed; reload.',
                      True)


class _ListingReaders:
    """The provider can stop once every reader of this exact listing has left."""

    def __init__(self, lock, retired):
        self.retired = retired
        self.lock = lock
        self.events = {}
        self.timeout_retry = None
        self.checking = False
        self.check_failed_through = 0

    def is_set(self):
        with self.lock:
            return self.retired.is_set() or all(event.is_set() for event in self.events.values())


class _ListingAttempt:
    """A late transport must not outlive its right to publish a result."""

    def __init__(self, readers):
        self.readers = readers
        self.expired = threading.Event()

    def is_set(self):
        return self.expired.is_set() or self.readers.is_set()

    def run(self, command, deadline, options, prepare):
        result = Future()

        def fetch():
            try:
                if prepare is not None:
                    prepare(self, deadline)
                result.set_result(query(command, self, deadline, **options))
            except Exception as error:
                result.set_exception(error)

        # A provider helper can still be reaping a cancelled subprocess. Only
        # the caller below owns the cache and the shared folder lock.
        threading.Thread(target=fetch, daemon=True, name='cloud-listing').start()
        try:
            remaining = deadline - time.monotonic()
            if remaining > 0:
                return result.result(timeout=remaining)
            raise TimeoutError
        except TimeoutError:
            self.expired.set()
            raise listing_timeout() from None


def listing_timeout():
    return CloudError('Cloud antwortet nicht rechtzeitig. Erneut laden oder Verbindung prüfen. / Cloud request timed out', True)


def account_timeout():
    return CloudError('Kontoprüfung dauert zu lange. Erneut laden. / Account check timed out. Retry.', True)


class _AccountCheck:
    def __init__(self, identity):
        self.result = Future()
        self.waiters = 0

        def check():
            try:
                self.result.set_result(identity())
            except Exception as error:
                self.result.set_exception(error)

        threading.Thread(target=check, daemon=True, name='cloud-account-check').start()

    def wait(self, cancel, deadline):
        while not cancel.is_set():
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise account_timeout()
            try:
                return self.result.result(timeout=min(.05, remaining))
            except TimeoutError:
                if self.result.done():
                    return self.result.result()
        raise RuntimeError('Abgebrochen / Cancelled')


class CloudListings:
    def __init__(self):
        self.lock = threading.Lock()
        self.locks = weakref.WeakValueDictionary()
        self.readers = {}
        self.cache = OrderedDict()
        self.cooldowns = {}
        self.revision = 0
        self.request_serial = 0
        self.completed_requests = {}
        self.recently_trashed = {}
        self.bindings = {}
        self.account_checks = {}
        self.renewals = {}

    def renew(self, generation, refresh, cancel, deadline):
        # The provider may finish saving a renewed login after the last
        # listing times out. A later reader can still join that same job.
        with self.lock:
            check = self.renewals.get(generation)
            started = check is None
            if started:
                check = self.renewals[generation] = _AccountCheck(refresh)

        def finished(_):
            with self.lock:
                self.renewals.pop(generation, None)

        if started:
            check.result.add_done_callback(finished)
        check.wait(cancel, deadline)

    def check_identity(self, key, identity, cancel, deadline):
        # Only a running read is shared. Late workers can resolve their own
        # future, but never modify the binding or cache after all waiters left.
        with self.lock:
            check = self.account_checks.get(key)
            if check is None or check.result.done():
                check = self.account_checks[key] = _AccountCheck(identity)
            check.waiters += 1
        try:
            return check.wait(cancel, deadline)
        finally:
            with self.lock:
                check.waiters -= 1
                if not check.waiters and self.account_checks.get(key) is check:
                    del self.account_checks[key]

    def binding(self, scope, identity):
        # Never hold the cache lock across a configuration read. If another
        # pane observed a change meanwhile, discard this potentially older read.
        for _ in range(3):
            with self.lock:
                previous = self.bindings.get(scope)
            digest = identity()
            with self.lock:
                current = self.bindings.get(scope)
                if current and current[0] == digest:
                    return current
                if current is not previous:
                    continue
                if current:
                    retired = current[1]
                    retired.set()
                    self._drop_binding(retired)
                self.bindings[scope] = digest, threading.Event()
                return self.bindings[scope]
        raise connection_changed()

    def current_binding(self, scope):
        with self.lock:
            return self.bindings.get(scope)

    def reject_binding(self, scope, observed):
        # A reply to an old probe must never evict a renewed session.
        with self.lock:
            if observed is not None and self.bindings.get(scope) is observed:
                del self.bindings[scope]
                observed[1].set()
                self._drop_binding(observed[1])

    def _drop_binding(self, retired):
        # Called under self.lock. Folder and root share a profile generation.
        for key in self.cache.keys() | self.cooldowns.keys() | self.completed_requests.keys():
            if isinstance(key, tuple) and key and key[0] is retired:
                self.cache.pop(key, None)
                self.cooldowns.pop(key, None)
                self.completed_requests.pop(key, None)

    def note_provider_trash(self, path, stamp):
        with self.lock:
            self.recently_trashed[path] = (time.monotonic() + 30, stamp, self.request_serial)

    def note_provider_restore(self, path):
        with self.lock:
            self.recently_trashed.pop(path, None)

    def trash_snapshot(self, directory, digest, rows):
        with self.lock:
            now = time.monotonic()
            self.recently_trashed = {path: value for path, value in self.recently_trashed.items() if value[0] > now}
            pending = {path: value for path, value in self.recently_trashed.items()
                       if path.parent == directory and value[1][0] == digest}
        # Only a new provider read can confirm disappearance. A cache hit
        # or a request already in flight at deletion cannot establish it.
        snapshot = {path: stamp for path, (_, stamp, _) in pending.items()}
        if not pending or rows.request_id is None or rows.warning:
            return snapshot
        names = set()
        for row in rows:
            name = row.get('Name')
            if not isinstance(name, str) or not name:
                return snapshot
            names.add(name)
        with self.lock:
            for path, marker in pending.items():
                if (rows.request_id > marker[2] and path.name not in names
                        and self.recently_trashed.get(path) is marker):
                    del self.recently_trashed[path]
        return snapshot

    def invalidate(self):
        """File mutations invalidate fallback lists and any older in-flight result."""
        with self.lock:
            self.revision += 1
            self.cache.clear()
            self.cooldowns.clear()

    def read(self, key, command, cancel, timeout=30, *, environment=None, kind=None, retry_at=None,
             recover_access=None, retired=None, verify=None, prepare=None):
        if retired is not None:
            key = (retired, key)
        requested = time.monotonic()
        deadline = requested + timeout
        with self.lock:
            self.request_serial += 1
            request_id = self.request_serial
            serial = self.locks.setdefault(key, threading.Lock())
            readers = self.readers.setdefault(key, _ListingReaders(self.lock, retired or threading.Event()))
            readers.events[request_id] = cancel
        try:
            result = self._read(key, command, cancel, deadline, environment, kind, request_id, serial, readers,
                                retry_at, recover_access, verify, prepare)
            # The other pane still needs the cached answer, even if the pane
            # that started the transport has navigated away.
            if cancel.is_set():
                raise RuntimeError('Abgebrochen / Cancelled')
            if readers.retired.is_set():
                raise connection_changed()
            return result
        except CloudError as error:
            if readers.retired.is_set() and not cancel.is_set():
                raise connection_changed() from None
            if error.authentication and retired is not None:
                with self.lock:
                    self._drop_binding(retired)
                    # Reject a result still in flight when access was lost.
                    self.revision += 1
            raise
        except RuntimeError:
            if readers.retired.is_set() and not cancel.is_set():
                raise connection_changed() from None
            raise
        finally:
            with self.lock:
                del readers.events[request_id]
                if not readers.events:
                    del self.readers[key]

    def _read(self, key, command, cancel, deadline, environment, kind, request_id, serial, readers, retry_at,
              recover_access, verify, prepare):
        while not serial.acquire(timeout=.05):
            if readers.retired.is_set():
                raise connection_changed()
            if cancel.is_set():
                raise RuntimeError('Abgebrochen / Cancelled')
            if time.monotonic() >= deadline:
                with self.lock:
                    if readers.checking or request_id <= readers.check_failed_through:
                        raise account_timeout()
                    cached = self.cache.get(key)
                    cooldown = self.cooldowns.get(key)
                    if cooldown and cooldown[0] > time.monotonic():
                        return self.stale(cached, cooldown[1], cooldown[0])
                    error = listing_timeout()
                    if readers.timeout_retry is None:
                        readers.timeout_retry = time.monotonic() + error.cooldown
                    return self.stale(cached, error, readers.timeout_retry)
        try:
            if cancel.is_set():
                raise RuntimeError('Abgebrochen / Cancelled')
            now = time.monotonic()
            with self.lock:
                if readers.retired.is_set():
                    raise connection_changed()
                cached = self.cache.get(key)
                cooldown = self.cooldowns.get(key)
                if request_id <= readers.check_failed_through:
                    raise account_timeout()
                completed_request = self.completed_requests.get(key, 0)
            # Repeated pane requests share one query; never present old data silently.
            refreshed_since_retry = cached and retry_at is not None and cached[0] >= retry_at
            if cached and not cooldown and (completed_request >= request_id or refreshed_since_retry):
                return CloudRows(cached[1], expires_at=cached[0] + LISTING_MAX_AGE)
            if cooldown and now < cooldown[0]:
                return self.stale(cached, cooldown[1], cooldown[0])
            for attempt in range(3):
                with self.lock:
                    if readers.retired.is_set():
                        raise connection_changed()
                    revision = self.revision
                try:
                    options = {} if environment is None else {'environment': environment}
                    if kind is not None:
                        options['kind'] = kind
                    if recover_access is not None:
                        options['recover_access'] = recover_access
                    rows = _ListingAttempt(readers).run(command, deadline, options, prepare)
                except CloudError as error:
                    if not error.retryable:
                        with self.lock:
                            self.cache.pop(key, None)
                            self.cooldowns.pop(key, None)
                        raise
                    with self.lock:
                        cached = self.cache.get(key)
                    if error.cooldown > 10 or (cached and time.monotonic() - cached[0] < LISTING_MAX_AGE):
                        retry_at = time.monotonic() + error.cooldown
                        with self.lock:
                            if readers.retired.is_set():
                                raise connection_changed()
                            if readers.timeout_retry is not None and time.monotonic() >= deadline:
                                retry_at = readers.timeout_retry
                            self.cooldowns[key] = (retry_at, error)
                        return self.stale(cached, error, retry_at)
                    remaining = deadline - time.monotonic()
                    if attempt == 2 or remaining <= 2 ** (attempt + 1):
                        with self.lock:
                            if readers.retired.is_set():
                                raise connection_changed()
                            retry_at = time.monotonic() + error.cooldown
                            self.cooldowns[key] = (retry_at, error)
                        raise error.with_retry_at(retry_at) from None
                    if cancel.wait(min(2 ** (attempt + 1), remaining)):
                        raise RuntimeError('Abgebrochen / Cancelled')
                else:
                    if verify is not None:
                        with self.lock:
                            readers.checking = True
                        try:
                            verify(readers, deadline)
                        except CloudError:
                            with self.lock:
                                readers.check_failed_through = self.request_serial
                            raise
                        finally:
                            with self.lock:
                                readers.checking = False
                    with self.lock:
                        if readers.retired.is_set():
                            raise connection_changed()
                        if revision != self.revision:
                            continue
                        observed_at = time.monotonic()
                        self.cache[key] = (observed_at, rows)
                        self.completed_requests[key] = self.request_serial
                        self.cache.move_to_end(key)
                        self.cooldowns.pop(key, None)
                        while len(self.cache) > 32:
                            old, _ = self.cache.popitem(last=False)
                            self.cooldowns.pop(old, None)
                            self.completed_requests.pop(old, None)
                    return CloudRows(rows, expires_at=observed_at + LISTING_MAX_AGE, request_id=request_id)
            raise CloudError('Dateiliste während Dateiänderungen erneut laden / Reload listing after file changes', True)
        finally:
            serial.release()

    def stale(self, cached, error, retry_at):
        if cached and time.monotonic() - cached[0] < LISTING_MAX_AGE:
            age = int(time.monotonic() - cached[0])
            return CloudRows(cached[1], f'Gespeicherte Dateiliste · {age} s alt · {error} / Cached listing', retry_at=retry_at,
                             expires_at=cached[0] + LISTING_MAX_AGE)
        raise error.with_retry_at(retry_at) from None
