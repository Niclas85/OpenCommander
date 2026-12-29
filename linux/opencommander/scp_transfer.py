"""Transfer explicitly named files through the system OpenSSH SCP client."""
from contextlib import suppress
from dataclasses import dataclass
from hashlib import sha256
from ipaddress import IPv6Address
from pathlib import Path, PurePosixPath
import os
import re
import shutil
import signal
import stat
import subprocess
import tempfile
from urllib.parse import quote, unquote, urlsplit

from .desktop import host_environment
from .filesystem import remote_location
from .operations import Cancelled, SafetyError
from .platform_support import local_name_budget, validate_component
from .path_probe import file_stamp
from .resumable_copy import open_regular, verify_mounts
from .transfer_store import guards_for


@dataclass(frozen=True)
class ScpFile:
    host: str
    port: int
    user: str
    path: PurePosixPath

    @property
    def uri(self):
        return f"scp://{self.user}@{self.host}:{self.port}{quote(str(self.path))}"


def parse_address(value):
    value = value.strip()
    if any(ord(character) < 32 for character in value):
        raise ValueError('Ungültige SCP-Adresse. / Invalid SCP address.')
    parsed = urlsplit(value if '://' in value else 'scp://' + value)
    host = parsed.hostname or ''
    if ':' in host:
        host = f'[{IPv6Address(host)}]'
    else:
        host = host.encode('idna').decode('ascii')
        if not re.fullmatch(r'[a-zA-Z0-9][a-zA-Z0-9.-]*', host):
            raise ValueError('Ungültiger SCP-Server. / Invalid SCP server.')
    user = unquote(parsed.username or '', errors='strict')
    name = unquote(parsed.path, errors='strict')
    if (parsed.scheme != 'scp' or parsed.password is not None or parsed.query or parsed.fragment
            or not re.fullmatch(r'[a-zA-Z0-9_][a-zA-Z0-9_.-]*', user)
            or not name.startswith('/') or name.startswith('//') or name.endswith('/')
            or any(part in ('', '.', '..') for part in name[1:].split('/'))
            or not name.isprintable() or '\\' in name or parsed.port == 0):
        raise ValueError('SCP-Dateipfad eingeben, etwa scp://benutzer@server/ordner/datei.txt. / '
                         'Enter an SCP file path, for example scp://user@server/folder/file.txt.')
    return ScpFile(host, parsed.port or 22, user, PurePosixPath(name))


def remote_name(source, *, parent=False):
    # Backslash quoting is understood by the remote shell and by the
    # client's filename-pattern check. Shell quote wrappers are not.
    path = str(source.path.parent).rstrip('/') + '/' if parent else str(source.path)
    encoded = re.sub(r'[^A-Za-z0-9_./-]', lambda match: '\\' + match[0], path)
    return f'{source.user}@{source.host}:{encoded}'


def run_scp(engine, endpoint, source, target, *, progress_file=None):
    executable = shutil.which('scp')
    if executable is None:
        raise SafetyError('OpenSSH-Client für SCP installieren. / Install the OpenSSH client for SCP.')
    args = [executable, '-O', '-B', '-q', '-P', str(endpoint.port),
            '-o', 'StrictHostKeyChecking=yes', '-o', 'ClearAllForwardings=yes',
            '-o', 'UpdateHostKeys=no', '-o', f'UserKnownHostsFile="{Path.home() / ".ssh/known_hosts"}"',
            '-o', 'ForwardAgent=no', '-o', 'ForwardX11=no',
            '-o', 'ConnectTimeout=10', '-o', 'ServerAliveInterval=10',
            '-o', 'ServerAliveCountMax=2', '--', str(source), str(target)]
    engine.check_cancel()
    with subprocess.Popen(args, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                          stderr=subprocess.DEVNULL, env=host_environment(),
                          start_new_session=True) as process:
        try:
            while process.poll() is None:
                engine.check_cancel()
                try:
                    process.wait(timeout=.15)
                except subprocess.TimeoutExpired:
                    if progress_file is not None:
                        with suppress(FileNotFoundError):
                            info = progress_file.lstat()
                            if stat.S_ISREG(info.st_mode):
                                engine.progress(info.st_size, progress_file.name)
        finally:
            if process.poll() is None:
                with suppress(ProcessLookupError):
                    os.killpg(process.pid, signal.SIGTERM)
                try:
                    process.wait(timeout=2)
                except subprocess.TimeoutExpired:
                    with suppress(ProcessLookupError):
                        os.killpg(process.pid, signal.SIGKILL)
                    process.wait()
    engine.check_cancel()
    if process.returncode:
        raise SafetyError('SCP fehlgeschlagen. Server, Dateipfad, SSH-Schlüssel und vertrauenswürdigen Hostschlüssel prüfen. / '
                          'SCP failed. Check the server, file path, SSH key and trusted host key.')


def receive(engine, source, folder):
    payload = folder / source.path.name
    run_scp(engine, source, remote_name(source), folder, progress_file=payload)
    # Keep OpenSSH filename checks enabled and accept only the requested file.
    if list(folder.iterdir()) != [payload] or not stat.S_ISREG(payload.lstat().st_mode):
        raise SafetyError('Unerwartete SCP-Antwort. / Unexpected SCP response.')
    return payload


def download(engine, source, directory):
    if not directory.is_dir() or remote_location(directory):
        raise SafetyError('Lokalen Zielordner auswählen. / Select a local destination folder.')
    engine.protect_state([directory / source.path.name])
    validate_component(source.path.name, budget=local_name_budget(directory))
    guards = guards_for([directory])
    with tempfile.TemporaryDirectory(prefix='scp-', dir=engine.state_dir) as scratch:
        payload = receive(engine, source, Path(scratch))
        verify_mounts(guards)
        return engine.transfer([payload], directory, conflict='keep')


def upload(engine, source, destination):
    from .commander_tools import digest

    if remote_location(source):
        raise SafetyError('Lokale Quelldatei auswählen. / Select a local source file.')
    engine.protect_state([source])
    guards = guards_for([source])
    with tempfile.TemporaryDirectory(prefix='scp-', dir=engine.state_dir) as scratch:
        root = Path(scratch)
        outgoing, incoming = root / 'outgoing', root / 'incoming'
        outgoing.mkdir()
        incoming.mkdir()
        payload = outgoing / destination.path.name
        expected = sha256()
        with os.fdopen(open_regular(source, os.O_RDONLY | os.O_NONBLOCK), 'rb') as inp, payload.open('xb') as out:
            original = file_stamp(os.fstat(inp.fileno()))
            for block in iter(lambda: inp.read(1024 * 1024), b''):
                engine.check_cancel()
                out.write(block)
                expected.update(block)
            if file_stamp(os.fstat(inp.fileno())) != original or file_stamp(source.lstat()) != original:
                raise SafetyError('SCP-Quelldatei wurde geändert. / SCP source file changed.')
        verify_mounts(guards, sources=(str(source),))
        operation = engine.begin('scp_upload')
        try:
            engine.check_cancel()
            try:
                # A trailing slash requires an existing directory. OpenSSH
                # sends the staged file under the exact destination basename.
                run_scp(engine, destination, payload, remote_name(destination, parent=True))
                received = receive(engine, destination, incoming)
                if digest(received, engine.cancel) != expected.digest():
                    raise SafetyError('SCP-Zieldatei stimmt nicht überein. / SCP destination contents differ.')
            except (OSError, SafetyError, Cancelled) as error:
                raise SafetyError('SCP-Upload nicht bestätigt. Die Zieldatei kann verändert sein. / '
                                  'SCP upload not confirmed. The destination file may have changed.\n'
                                  + str(error)) from None
            with engine.history_lock:
                operation['records'].append(dict(source=str(source), destination=destination.uri,
                                                 kind='scp_upload', backup=None, snapshot=None, reverted=False))
        finally:
            engine.finish(operation)
        return operation
