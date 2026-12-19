"""App-private, checksum-verified rclone runtime; system mounts are untouched."""
import hashlib
import os
import platform
import re
import shutil
import subprocess
import tempfile
import urllib.request
import zipfile
import sys
from pathlib import Path
from .platform_support import host_environment


def runtime_root():
    if os.name == 'nt':
        from .platform_support import data_directory
        return data_directory() / 'runtime'
    base = Path(os.environ.get('XDG_DATA_HOME', Path.home() / '.local/share'))
    return base / 'opencommander/runtime'


def _bundled_windows_tool(name):
    if os.name != 'nt' or not getattr(sys, 'frozen', False):
        return None
    application = Path(sys.executable).parent
    if Path(sys.executable).name.casefold() == 'opencommanderhelper.exe' and application.name == 'helpers':
        application = application.parent
    bundled = application / 'tools' / name
    return str(bundled) if bundled.is_file() else None


def icloud_binary():
    return verified_listing_binary() or _bundled_windows_tool('OpenCommanderICloudRclone.exe')


def verified_listing_binary():
    return _bundled_windows_tool('OpenCommanderCloudRclone.exe')


def binary():
    bundled = _bundled_windows_tool('rclone.exe')
    if bundled:
        return bundled
    local = runtime_root() / ('rclone.exe' if os.name == 'nt' else 'rclone')
    return str(local) if local.is_file() and os.access(local, os.X_OK) else shutil.which('rclone')


def ensure_cloud_backend(cancel):
    executable = binary()
    if executable:
        info = subprocess.run([executable, 'version'], capture_output=True, text=True,
                              timeout=10, env=host_environment())
        match = re.search(r'rclone v(\d+)\.(\d+)\.(\d+)', info.stdout)
        # Current SRP authentication requires a recent iCloud implementation.
        if match and tuple(map(int, match.groups())) >= (1, 75, 2):
            return executable
    return install(cancel)


def fetch(url, cancel, destination=None):
    with urllib.request.urlopen(urllib.request.Request(url, headers={'User-Agent': 'OpenCommander-Linux/0.3.6'}), timeout=30) as response:
        data = bytearray()
        while True:
            if cancel.is_set():
                raise RuntimeError('Abgebrochen / Cancelled')
            block = response.read(1024 * 1024)
            if not block:
                break
            if destination is None:
                data.extend(block)
                if len(data) > 2 * 1024 * 1024:
                    raise RuntimeError('Invalid runtime metadata')
            else:
                destination.write(block)
        return bytes(data)


def install(cancel):
    arch = {'x86_64': 'amd64', 'amd64': 'amd64', 'aarch64': 'arm64', 'arm64': 'arm64'}.get(platform.machine().lower())
    if not arch:
        raise RuntimeError('Unsupported runtime architecture')
    version = fetch('https://downloads.rclone.org/version.txt', cancel).decode().strip()
    if not re.fullmatch(r'rclone v\d+\.\d+\.\d+', version):
        raise RuntimeError('Invalid rclone release version')
    version = version.split()[1]
    system = 'windows' if os.name == 'nt' else 'linux'
    executable_name = 'rclone.exe' if os.name == 'nt' else 'rclone'
    name = f'rclone-{version}-{system}-{arch}'
    base = f'https://downloads.rclone.org/{version}/'
    checksums = fetch(base + 'SHA256SUMS', cancel).decode()
    expected = next((line.split()[0] for line in checksums.splitlines()
                     if line.split() and line.split()[-1].lstrip('*') == name + '.zip'), None)
    if not expected or not re.fullmatch(r'[a-fA-F0-9]{64}', expected):
        raise RuntimeError('Missing official rclone checksum')
    root = runtime_root()
    root.mkdir(parents=True, mode=0o700, exist_ok=True)
    os.chmod(root, 0o700)
    with tempfile.TemporaryDirectory(prefix='download-', dir=root) as temp:
        archive = Path(temp) / 'runtime.zip'
        with archive.open('wb') as stream:
            fetch(base + name + '.zip', cancel, stream)
        actual = hashlib.sha256(archive.read_bytes()).hexdigest()
        if actual.lower() != expected.lower():
            raise RuntimeError('rclone checksum mismatch; installation stopped')
        with zipfile.ZipFile(archive) as package:
            executable = Path(temp) / executable_name
            executable.write_bytes(package.read(name + '/' + executable_name))
            license_text = package.read(name + '/README.txt')
        executable.chmod(0o700)
        # Validate before atomically replacing only the private executable.
        subprocess.run([str(executable), 'version'], capture_output=True, check=True,
                       timeout=10, env=host_environment())
        if cancel.is_set():
            raise RuntimeError('Abgebrochen / Cancelled')
        (root / 'rclone-README.txt').write_bytes(license_text)
        os.replace(executable, root / executable_name)
    return str(root / executable_name)
