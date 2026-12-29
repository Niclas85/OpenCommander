"""Fetch an explicitly named file through the system OpenSSH SCP client."""
from contextlib import suppress
from dataclasses import dataclass
from ipaddress import IPv6Address
from pathlib import Path, PurePosixPath
import os
import re
import shutil
import signal
import stat
import subprocess
import tempfile
from urllib.parse import unquote, urlsplit

from .desktop import host_environment
from .filesystem import remote_location
from .operations import SafetyError
from .platform_support import local_name_budget, validate_component
from .resumable_copy import verify_mounts
from .transfer_store import guards_for


@dataclass(frozen=True)
class ScpFile:
    host: str
    port: int
    user: str
    path: PurePosixPath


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


def download(engine, source, directory):
    if not directory.is_dir() or remote_location(directory):
        raise SafetyError('Lokalen Zielordner auswählen. / Select a local destination folder.')
    destination = directory / source.path.name
    engine.protect_state([destination])
    validate_component(destination.name, budget=local_name_budget(directory))
    guards = guards_for([directory])
    executable = shutil.which('scp')
    if executable is None:
        raise SafetyError('OpenSSH-Client für SCP installieren. / Install the OpenSSH client for SCP.')
    engine.check_cancel()
    with tempfile.TemporaryDirectory(prefix='scp-', dir=engine.state_dir) as scratch:
        folder = Path(scratch)
        payload = folder / source.path.name
        # The legacy protocol sends the remote path through the server shell.
        # Keep OpenSSH filename checks enabled and accept only the requested file.
        # Backslash quoting is understood by the remote shell and by the
        # client's filename-pattern check. Shell quote wrappers are not.
        remote_path = re.sub(r'[^A-Za-z0-9_./-]', lambda match: '\\' + match[0], str(source.path))
        remote = f'{source.user}@{source.host}:{remote_path}'
        args = [executable, '-O', '-B', '-q', '-P', str(source.port),
                '-o', 'StrictHostKeyChecking=yes', '-o', 'ClearAllForwardings=yes',
                '-o', 'UpdateHostKeys=no', '-o', f'UserKnownHostsFile="{Path.home() / ".ssh/known_hosts"}"',
                '-o', 'ForwardAgent=no', '-o', 'ForwardX11=no',
                '-o', 'ConnectTimeout=10', '-o', 'ServerAliveInterval=10',
                '-o', 'ServerAliveCountMax=2', '--', remote, str(folder)]
        with subprocess.Popen(args, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                              stderr=subprocess.DEVNULL, env=host_environment(),
                              start_new_session=True) as process:
            try:
                while process.poll() is None:
                    engine.check_cancel()
                    try:
                        process.wait(timeout=.15)
                    except subprocess.TimeoutExpired:
                        with suppress(FileNotFoundError):
                            info = payload.lstat()
                            if stat.S_ISREG(info.st_mode):
                                engine.progress(info.st_size, payload.name)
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
        if list(folder.iterdir()) != [payload] or not stat.S_ISREG(payload.lstat().st_mode):
            raise SafetyError('Unerwartete SCP-Antwort. / Unexpected SCP response.')
        verify_mounts(guards)
        return engine.transfer([payload], directory, conflict='keep')
