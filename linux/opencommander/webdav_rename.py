"""Conditional file MOVE for saved pCloud WebDAV connections."""
import base64
import configparser
from contextlib import contextmanager
from dataclasses import dataclass
from email.utils import parsedate_to_datetime
import hashlib
from http.client import HTTPException, HTTPSConnection
import json
from pathlib import Path
import re
import ssl
import time
from urllib.parse import quote, urlsplit

from . import cloud_rename, cloud_trash, commander_tools, server_connections
from .external_cloud import root_for
from .operations import ConflictChanged, SafetyError


UNCONFIRMED = ('WebDAV-Umbenennung nicht bestätigt. Historie prüfen. / '
               'WebDAV rename unconfirmed. Check History.')
NO_REVISION = ('WebDAV liefert keine prüfbare Dateiversion. / '
               'WebDAV did not provide a verifiable file version.')
NO_MOVE = ('WebDAV meldet keine Unterstützung für bedingtes Umbenennen. / '
           'WebDAV did not advertise support for conditional rename.')
ETAG = re.compile(r'"[\x21\x23-\x7e]{1,512}"')
MOVE_CONFIRMATION_DELAYS = (.35, .55, 1, 1.8, 3)


def profile_for(main, path):
    for profile in main.online_profiles:
        address = profile.get('webdav_url') if profile['kind'] == 'webdav' else None
        if address and profile.get('server_login') and profile.get('auth_mode') == 'password':
            try:
                if cloud_trash.is_pcloud_webdav(urlsplit(address)) and path.is_relative_to(root_for(main, profile)):
                    return profile
            except ValueError:
                continue
    return None


class _ReadForbidden(server_connections.WebDAVAuthenticationError):
    """A denied metadata read is never proof that a file is absent."""


class Session:
    def __init__(self, main, profile, check):
        self.check = check
        self.root = root_for(main, profile)
        path = Path(main.state_dir) / 'online' / 'rclone.conf'
        config = configparser.ConfigParser(interpolation=None)
        try:
            with path.open(encoding='utf-8') as stream:
                config.read_file(stream)
            section = dict(config[profile['id']])
            server_connections.webdav_flags(profile, section)
            self.address = urlsplit(section['url'])
            if self.address.scheme != 'https':
                raise ValueError
        except (OSError, ValueError, KeyError, configparser.Error):
            raise SafetyError(cloud_trash.CHANGED) from None
        self.binding = hashlib.sha256(json.dumps(
            [section, profile.get('tls_ca_sha256')], sort_keys=True).encode()).hexdigest()
        self.context = ssl.create_default_context()
        if profile.get('tls_ca_path'):
            try:
                with Path(profile['tls_ca_path']).open('rb') as stream:
                    ca = stream.read(2 * 1024**2 + 1)
                if len(ca) > 2 * 1024**2 or hashlib.sha256(ca).hexdigest() != profile['tls_ca_sha256']:
                    raise ValueError
                self.context.load_verify_locations(cadata=ca.decode('ascii'))
            except (OSError, ValueError, KeyError):
                raise SafetyError(cloud_trash.CHANGED) from None
        secret = server_connections.server_secret(main, profile)
        if not secret or any(ord(char) < 32 or ord(char) == 127 for char in secret):
            raise server_connections.WebDAVAuthenticationError('WebDAV-Anmeldung prüfen. / Check WebDAV sign-in.')
        if profile['auth_mode'] == 'token':
            self.authorization = 'Bearer ' + secret
        else:
            self.authorization = 'Basic ' + base64.b64encode((section['user'] + ':' + secret).encode()).decode('ascii')

    def resource(self, path):
        relative = cloud_trash.relative_path(path.relative_to(self.root).as_posix())
        return self.address.path + quote(relative, safe='/')

    @contextmanager
    def response(self, method, path, headers=None):
        self.check()
        connection = HTTPSConnection(self.address.hostname, self.address.port or 443,
                                     timeout=10, context=self.context)
        try:
            connection.request(method, self.resource(path),
                               headers={'Authorization': self.authorization, **(headers or {})})
            response = connection.getresponse()
            if method == 'HEAD' and response.status == 403:
                raise _ReadForbidden('WebDAV-Zugriff verweigert. / WebDAV access denied. (HEAD: HTTP 403)')
            if response.status in (401, 403):
                raise server_connections.WebDAVAuthenticationError('WebDAV-Zugriff verweigert. / WebDAV access denied.')
            yield response
        except (OSError, HTTPException):
            raise SafetyError(UNCONFIRMED) from None
        finally:
            connection.close()

    def request(self, method, path, headers=None):
        with self.response(method, path, headers) as response:
            return response.status, response.headers

    def present(self, path):
        code, _ = self.request('HEAD', path, {'Cache-Control': 'no-cache'})
        if code == 404:
            return False
        if code == 200:
            return True
        raise SafetyError(UNCONFIRMED)

    def version(self, path):
        code, headers = self.request('HEAD', path, {'Cache-Control': 'no-cache'})
        if code == 404:
            return None
        etag = headers.get('ETag', '')
        size = headers.get('Content-Length', '')
        modified = headers.get('Last-Modified', '')
        if code != 200 or not ETAG.fullmatch(etag) or not re.fullmatch(r'[0-9]{1,20}', size):
            raise SafetyError(NO_REVISION)
        return [etag, int(size), modified]

    def sha256(self, path, version):
        digest = hashlib.sha256()
        remaining = version[1]
        headers = {'If-Match': version[0], 'Cache-Control': 'no-cache', 'Accept-Encoding': 'identity'}
        with self.response('GET', path, headers) as response:
            if response.status != 200 or response.getheader('ETag') != version[0]:
                raise SafetyError(NO_REVISION)
            while remaining:
                self.check()
                block = response.read(min(1024 * 1024, remaining))
                if not block:
                    raise SafetyError(UNCONFIRMED)
                digest.update(block)
                remaining -= len(block)
            if response.read(1):
                raise SafetyError(UNCONFIRMED)
        return digest.hexdigest()

    def move(self, source, destination, version):
        target = self.address._replace(path=self.resource(destination)).geturl()
        code, _ = self.request('MOVE', source, {'Destination': target, 'Overwrite': 'F', 'If-Match': version[0]})
        if code in (404, 409, 412, 423):
            raise ConflictChanged(cloud_trash.CHANGED)
        if code != 201:
            raise SafetyError(f'{UNCONFIRMED} (MOVE: HTTP {code})')

    def require_move(self, source):
        code, headers = self.request('OPTIONS', source)
        compliance = {part.strip() for part in headers.get('DAV', '').split(',')}
        methods = {part.strip().upper() for part in headers.get('Allow', '').split(',')}
        if code not in (200, 204) or '1' not in compliance or 'MOVE' not in methods:
            raise SafetyError(NO_MOVE)

    def at_destination(self, source, destination, version):
        return self.version(source) is None and self.version(destination) == version

    def confirm_move(self, source, destination, version):
        # A successful MOVE can precede the switch to fresh metadata. Only
        # retry the observations and keep both the version and absence checks.
        detail = 'HEAD'
        for attempt, delay in enumerate(MOVE_CONFIRMATION_DELAYS):
            self.check()
            if delay:
                time.sleep(delay)
            try:
                remaining = self.version(source)
                if remaining is not None and remaining != version:
                    detail = 'HEAD source version'
                    # The old name can briefly carry a different ETag even
                    # while size and modification time still match. Only
                    # re-read it. Never accept or act on that other version.
                    if remaining[1:] == version[1:]:
                        continue
                    break
                published = self.version(destination)
            except _ReadForbidden:
                # Only after HTTP 201, allow one fresh metadata observation.
                # Never repeat the MOVE, a 401, or a denied preflight request.
                if attempt:
                    raise
                continue
            if remaining is None and published == version:
                return
            detail = 'HEAD source present' if remaining is not None else 'HEAD destination missing'
            if published is not None and published != version:
                detail = 'HEAD destination version'
                if published[1:] != version[1:]:
                    break
        raise SafetyError(f'{UNCONFIRMED} ({detail})')


@dataclass(frozen=True)
class Row:
    source: Path
    destination: Path
    proof: dict


@dataclass(frozen=True)
class Plan:
    rows: tuple[Row, ...]


def observe(session, profile, entry):
    version = session.version(entry.path)
    if version is None or version[1] != entry.size:
        raise SafetyError(cloud_trash.CHANGED)
    if version[2] and entry.modified:
        try:
            modified = parsedate_to_datetime(version[2]).timestamp()
        except (ValueError, TypeError, OverflowError):
            raise SafetyError(NO_REVISION) from None
        if abs(entry.modified - modified) >= 1:
            raise SafetyError(cloud_trash.CHANGED)
    return {'profile_id': profile['id'], 'binding': session.binding, 'version': version}


def bound_session(main, engine, source, destination, proof):
    profile = profile_for(main, source) if main is not None else None
    if (not profile or profile['id'] != proof['profile_id'] or source.parent != destination.parent
            or source.name == destination.name):
        raise SafetyError(cloud_trash.CHANGED)
    session = Session(main, profile, engine.check_cancel)
    if session.binding != proof['binding']:
        raise SafetyError(cloud_trash.CHANGED)
    return session


def check_row(session, row):
    if session.version(row.source) != row.proof['version']:
        raise SafetyError(cloud_trash.CHANGED)
    if session.version(row.destination) is not None:
        raise ConflictChanged(cloud_trash.CHANGED)


def preview(main, profile, entries, rule, cancel, report):
    if not entries or any(entry.directory or entry.link for entry in entries):
        raise SafetyError('Bedingtes WebDAV-Umbenennen unterstützt reguläre Dateien. / Conditional WebDAV rename requires regular files.')
    session = Session(main, profile, lambda: commander_tools.check(cancel))
    selected = {entry.path: entry for entry in entries}
    rules = commander_tools.rename_plan(selected, *rule, inspect=lambda _path: (False, ()),
                                       available=lambda _source, target: session.version(target) is None,
                                       cancel=cancel)
    result = []
    for row in rules:
        if row.source.name != row.destination.name:
            result.append(Row(row.source, row.destination, observe(session, profile, selected[row.source])))
            report(len(result), row.source.name)
    return Plan(tuple(result))


def apply(main, engine, plan, *, label='multi_rename'):
    if not plan.rows:
        return
    first = plan.rows[0]
    session = bound_session(main, engine, first.source, first.destination, first.proof)
    for row in plan.rows:
        if row.source.parent != first.source.parent or row.destination.parent != first.source.parent:
            raise SafetyError(cloud_trash.CHANGED)
        check_row(session, row)
        session.require_move(row.source)
    operation = engine.begin(label)
    try:
        for row in plan.rows:
            check_row(session, row)
            record = cloud_rename.append_record(engine, operation, row, 'webdav_rename', row.proof)
            try:
                session.move(row.source, row.destination, row.proof['version'])
            except (ConflictChanged, server_connections.WebDAVAuthenticationError):
                cloud_rename.remove_record(engine, operation, record)
                raise
            # A stale pre-MOVE view must not be mistaken for a completed Undo.
            mark_pending(engine, record, 'forward')
            session.confirm_move(row.source, row.destination, row.proof['version'])
            mark_pending(engine, record, None)
    finally:
        engine.finish(operation)


def mark_pending(engine, record, direction):
    with engine.history_lock:
        if direction is None:
            record.pop('webdav_pending_confirmation', None)
        else:
            record['webdav_pending_confirmation'] = direction
        engine.save()


def restore(main, engine, operation, record):
    source, destination = Path(record['source']), Path(record['destination'])
    proof = record['webdav_rename']
    session = bound_session(main, engine, source, destination, proof)
    version = proof['version']
    pending = record.get('webdav_pending_confirmation')
    if pending == 'reverse':
        # Undo already received 201. Reconcile without issuing another MOVE.
        session.confirm_move(destination, source, version)
    else:
        if pending == 'forward':
            session.confirm_move(source, destination, version)
        elif pending is not None:
            raise SafetyError(cloud_trash.CHANGED)
        elif session.at_destination(destination, source, version):
            cloud_rename.remove_record(engine, operation, record)
            return
        elif not session.at_destination(source, destination, version):
            raise SafetyError(cloud_trash.CHANGED)
        session.require_move(destination)
        session.move(destination, source, version)
        mark_pending(engine, record, 'reverse')
        session.confirm_move(destination, source, version)
    cloud_rename.remove_record(engine, operation, record)
