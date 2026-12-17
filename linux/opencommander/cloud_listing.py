"""Bounded, read-only cloud queries with coalescing and an explicit stale cache."""
from collections import OrderedDict
import json
import re
import subprocess
import threading
import time
import weakref

from .desktop import host_environment
from . import provider_process


class CloudError(RuntimeError):
    def __init__(self, message, retryable=False, cooldown=10, *, authentication=False):
        super().__init__(message)
        self.retryable = retryable
        self.cooldown = cooldown
        self.authentication = authentication


class CloudRows(list):
    def __init__(self, rows, warning=''):
        super().__init__(rows)
        self.warning = warning


def provider_error(stderr):
    # Only classify stderr: never display provider output or credential fragments.
    value = stderr.lower()
    if 'defaultperminuteperproject' in value:
        return CloudError('Google-Anfragelimit der gemeinsamen Anwendung erreicht. Unter Einstellungen → Online-Orte '
                          'eine eigene Google-Client-ID verwenden und erneut anmelden. Bitte mindestens eine Minute warten. / '
                          'Google application quota exceeded; configure your own Google client ID and sign in again.', True, 60)
    if any(term in value for term in ('ratelimitexceeded', 'rate_limit_exceeded', 'userratelimitexceeded',
                                      'quota exceeded', '429', 'too many requests')):
        return CloudError('Cloud-Dienst begrenzt gerade die Anfragen. Bitte kurz warten und erneut laden. / Provider rate limit; retry shortly', True)
    if any(term in value for term in ('timeout', 'timed out', 'temporary failure', 'connection reset',
            'connection refused', 'network is unreachable', 'no such host', '": service unavailable',
                                      'server error', '503 service', '502 bad gateway', '504 gateway', '500 internal')):
        return CloudError('Cloud-Verbindung vorübergehend unterbrochen. Erneut laden. / Temporary cloud connection error', True)
    pcloud_token_rejected = any(term in value for term in (
        "pcloud error: invalid 'access_token' provided. (2094)",
        "pcloud error: revoked 'access_token' provided",
    ))
    if pcloud_token_rejected or any(term in value for term in (
            'invalid_grant', 'invalid refresh token', 'refresh token expired', 'refresh token revoked',
            "couldn't decrypt password", 'invalid credentials', 'invalid session')):
        return CloudError('Cloud-Anmeldung abgelaufen oder ungültig. Unter Einstellungen → Verbindungen erneut anmelden. / Sign in again',
                          authentication=True)
    # A rejected access token can still be renewed using the saved login.
    if re.search(r'\b401\b', value) or any(term in value for term in (
            'unauthorized', 'invalidauthenticationtoken', 'token expired')):
        return CloudError('Cloud-Dienst akzeptiert den Zugriff gerade nicht. Erneut laden. / Cloud access temporarily rejected; retry.',
                          True)
    return CloudError('Cloud-Ordner nicht erreichbar. Verbindung und Zugriffsrechte prüfen. / Cloud folder unavailable')


def query(command, cancel, deadline, *, environment=None, single_item=False):
    if cancel.is_set():
        raise RuntimeError('Abgebrochen / Cancelled')
    environment = host_environment() if environment is None else environment
    try:
        result = provider_process.run(command, environment=environment, deadline=deadline, cancel=cancel)
        if result is None:
            result = _direct_query(command, cancel, deadline, environment)
    except subprocess.TimeoutExpired:
        raise CloudError('Cloud antwortet nicht rechtzeitig. Erneut laden oder Verbindung prüfen. / Cloud request timed out', True) from None
    if result.returncode:
        raise provider_error(result.stderr)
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


class CloudListings:
    def __init__(self):
        self.lock = threading.Lock()
        self.locks = weakref.WeakValueDictionary()
        self.cache = OrderedDict()
        self.cooldowns = {}
        self.revision = 0
        self.request_serial = 0
        self.completed_requests = {}
        self.recently_trashed = {}

    def note_provider_trash(self, path, stamp):
        with self.lock:
            self.recently_trashed[path] = (time.monotonic() + 30, stamp)

    def trash_snapshot(self):
        with self.lock:
            now = time.monotonic()
            self.recently_trashed = {path: value for path, value in self.recently_trashed.items() if value[0] > now}
            return {path: stamp for path, (_, stamp) in self.recently_trashed.items()}

    def invalidate(self):
        """File mutations invalidate fallback lists and any older in-flight result."""
        with self.lock:
            self.revision += 1
            self.cache.clear()
            self.cooldowns.clear()

    def read(self, key, command, cancel, timeout=30, *, environment=None):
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
            for attempt in range(3):
                with self.lock:
                    revision = self.revision
                try:
                    rows = (query(command, cancel, deadline) if environment is None else
                            query(command, cancel, deadline, environment=environment))
                except CloudError as error:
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
