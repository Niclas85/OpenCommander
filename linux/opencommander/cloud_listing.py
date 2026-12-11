"""Bounded, read-only cloud queries with coalescing and an explicit stale cache."""
from collections import OrderedDict
import json
import subprocess
import threading
import time
import weakref

from .cloud_config import icloud_session_expired, icloud_session_message
from .platform_support import host_environment


class CloudError(RuntimeError):
    def __init__(self, message, retryable=False, cooldown=10, *, retry_authorization=False):
        super().__init__(message)
        self.retryable = retryable
        self.cooldown = cooldown
        self.retry_authorization = retry_authorization


class CloudRows(list):
    def __init__(self, rows, warning=''):
        super().__init__(rows)
        self.warning = warning


def provider_error(stderr):
    # Only classify stderr: never display provider output or credential fragments.
    value = stderr.lower()
    if '421' in value and icloud_session_expired(value):
        return CloudError(icloud_session_message())
    if 'defaultperminuteperproject' in value:
        return CloudError('Google-Anfragelimit der gemeinsamen Anwendung erreicht. Unter Einstellungen → Online-Orte '
                          'eine eigene Google-Client-ID verwenden und erneut anmelden. Bitte mindestens eine Minute warten. / '
                          'Google application quota exceeded; configure your own Google client ID and sign in again.', True, 60)
    if any(term in value for term in ('invalid_grant', 'unauthorized', '401', 'token expired',
                                      'invalid_access_token', 'expired_access_token', 'invalidauthenticationtoken',
                                      "couldn't decrypt password", 'invalid credentials', 'invalid session')):
        return CloudError('Cloud-Anmeldung abgelaufen oder ungültig. Unter Einstellungen → Online-Orte erneut anmelden. / Sign in again',
                          retry_authorization='invalid_grant' not in value and any(term in value for term in
                              ('401', 'token expired', 'expired_access_token', 'invalidauthenticationtoken')))
    if any(term in value for term in ('insufficient storage', 'storage quota exceeded', 'storagequotaexceeded', 'insufficient_space')):
        return CloudError('Cloud-Speicher voll. Speicherplatz freigeben und erneut versuchen. / '
                          'Cloud storage is full. Free some space and try again.')
    if any(term in value for term in ('ratelimitexceeded', 'rate_limit_exceeded', 'userratelimitexceeded',
                                      'quota exceeded', '429', 'too many requests')):
        return CloudError('Cloud-Dienst begrenzt gerade die Anfragen. Bitte kurz warten und erneut laden. / Provider rate limit; retry shortly', True)
    if any(term in value for term in ('timeout', 'timed out', 'temporary failure', 'connection reset',
                                      'connection refused', 'network is unreachable', 'no such host',
                                      'server error', '503 service', 'bad gateway', '504 gateway', '500 internal')):
        return CloudError('Cloud-Verbindung vorübergehend unterbrochen. Erneut laden. / Temporary cloud connection error', True)
    return CloudError('Cloud-Ordner nicht erreichbar. Verbindung und Zugriffsrechte prüfen. / Cloud folder unavailable')


def query(command, cancel, deadline, *, environment=None):
    if cancel.is_set():
        raise RuntimeError('Abgebrochen / Cancelled')
    with subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE, encoding='utf-8',
                          env=host_environment() if environment is None else environment) as process:
        try:
            while True:
                if cancel.is_set():
                    raise RuntimeError('Abgebrochen / Cancelled')
                if time.monotonic() >= deadline:
                    raise CloudError('Cloud antwortet nicht rechtzeitig. Erneut laden oder Verbindung prüfen. / Cloud request timed out', True)
                try:
                    output, error = process.communicate(timeout=min(.1, max(.001, deadline - time.monotonic())))
                    break
                except subprocess.TimeoutExpired:
                    continue
            if process.returncode:
                raise provider_error(error)
            try:
                rows = json.loads(output)
                if not isinstance(rows, list) or not all(isinstance(row, dict) for row in rows):
                    raise ValueError('Invalid listing')
            except (ValueError, TypeError):
                raise CloudError('Ungültige Antwort vom Cloud-Dienst. Erneut laden. / Invalid cloud response') from None
            return rows
        finally:
            if process.poll() is None:
                process.kill()
                process.communicate()


def drive_directory_size(binary, config_path, remote, cancel):
    """Count only real Drive descendants and keep readable siblings on failure."""
    deadline = time.monotonic() + 10
    prefix = [binary, '--config', str(config_path), 'lsjson', '--drive-skip-shortcuts', '--no-mimetype',
              '--contimeout', '5s', '--timeout', '10s', '--retries', '1', '--low-level-retries', '1', '--']
    result = dict(bytes=0, files=0, directories=0, errors=0, complete=True)
    pending = [remote]
    scanned = 0
    while pending:
        if time.monotonic() >= deadline or scanned >= 100000:
            result['complete'] = False
            return result
        folder = pending.pop()
        try:
            rows = query([*prefix, folder], cancel, deadline)
        except CloudError:
            if folder == remote:
                raise
            result['errors'] += 1
            continue
        for row in rows:
            if cancel.is_set():
                raise RuntimeError('Abgebrochen / Cancelled')
            if time.monotonic() >= deadline or scanned >= 100000:
                result['complete'] = False
                return result
            scanned += 1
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
    result['complete'] = not result['errors']
    return result


class CloudListings:
    def __init__(self):
        self.lock = threading.Lock()
        self.locks = weakref.WeakValueDictionary()
        self.cache = OrderedDict()
        self.cooldowns = {}
        self.revision = 0
        self.request_serial = 0
        self.completed_requests = {}

    def invalidate(self):
        """File mutations invalidate fallback lists and any older in-flight result."""
        with self.lock:
            self.revision += 1
            self.cache.clear()
            self.cooldowns.clear()

    def read(self, key, command, cancel, timeout=30):
        requested = time.monotonic()
        deadline = requested + timeout
        with self.lock:
            self.request_serial += 1
            request_id = self.request_serial
            serial = self.locks.setdefault(key, threading.Lock())
        while not serial.acquire(timeout=.05):
            if cancel.is_set():
                raise RuntimeError('Abgebrochen / Cancelled')
            if time.monotonic() >= deadline:
                raise CloudError('Cloud-Abfrage wartet zu lange. Erneut laden. / Cloud query timed out', True)
        try:
            if cancel.is_set():
                raise RuntimeError('Abgebrochen / Cancelled')
            now = time.monotonic()
            with self.lock:
                cached = self.cache.get(key)
                cooldown = self.cooldowns.get(key)
                completed_request = self.completed_requests.get(key, 0)
            # Repeated pane requests share one query; never present old data silently.
            if cached and completed_request >= request_id and not cooldown:
                return CloudRows(cached[1])
            if cooldown and now < cooldown[0]:
                return self.stale(key, cached, cooldown[1])
            retried_authorization = False
            onedrive = isinstance(key, tuple) and key[0] == 'onedrive'
            for attempt in range(3):
                with self.lock:
                    revision = self.revision
                try:
                    rows = query(command, cancel, deadline)
                except CloudError as error:
                    # OneDrive may reject a cached bearer while rclone is renewing the session.
                    # A fresh read sees the latest private config; never retry a write or revocation.
                    if onedrive and error.retry_authorization:
                        if not retried_authorization and attempt < 2 and not cancel.is_set() and time.monotonic() < deadline:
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
                    if error.cooldown > 10 or (cached and time.monotonic() - cached[0] < 300):
                        with self.lock:
                            self.cooldowns[key] = (time.monotonic() + error.cooldown, error)
                        return self.stale(key, cached, error)
                    remaining = deadline - time.monotonic()
                    if attempt == 2 or remaining <= 2 ** (attempt + 1):
                        with self.lock:
                            self.cooldowns[key] = (time.monotonic() + error.cooldown, error)
                        raise
                    if cancel.wait(min(2 ** (attempt + 1), remaining)):
                        raise RuntimeError('Abgebrochen / Cancelled')
                else:
                    with self.lock:
                        if revision != self.revision:
                            continue
                        self.cache[key] = (time.monotonic(), rows)
                        self.completed_requests[key] = self.request_serial
                        self.cache.move_to_end(key)
                        self.cooldowns.pop(key, None)
                        while len(self.cache) > 32:
                            old, _ = self.cache.popitem(last=False)
                            self.cooldowns.pop(old, None)
                            self.completed_requests.pop(old, None)
                    return CloudRows(rows)
            raise CloudError('Dateiliste während Dateiänderungen erneut laden / Reload listing after file changes', True)
        finally:
            serial.release()

    def stale(self, key, cached, error):
        if cached and time.monotonic() - cached[0] < 300:
            age = int(time.monotonic() - cached[0])
            return CloudRows(cached[1], f'Gespeicherte Dateiliste · {age} s alt · {error} / Cached listing')
        raise error
