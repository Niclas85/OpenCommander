"""Small platform boundary shared by both desktop builds."""
import os
from pathlib import Path
import stat
import sys

WINDOWS = sys.platform == 'win32'
PLATFORM_NAME = 'Windows' if WINDOWS else 'Linux'


def host_environment():
    """Environment for native tools, also usable by helpers without Qt."""
    env = os.environ.copy()
    if 'LD_LIBRARY_PATH_ORIG' in env:
        env['LD_LIBRARY_PATH'] = env.pop('LD_LIBRARY_PATH_ORIG')
    else:
        env.pop('LD_LIBRARY_PATH', None)
    env.pop('QT_PLUGIN_PATH', None)
    env.pop('QT_QPA_PLATFORM_PLUGIN_PATH', None)
    return env


def data_directory():
    if WINDOWS:
        return Path(os.environ.get('LOCALAPPDATA', Path.home() / 'AppData/Local')) / 'OpenCommander'
    return Path(os.environ.get('XDG_DATA_HOME', Path.home() / '.local/share')) / 'opencommander'


def root_directory():
    return Path(Path.home().anchor) if WINDOWS else Path('/')


def helper_command(name):
    if WINDOWS:
        if getattr(sys, 'frozen', False):
            return [str(Path(sys.executable).parent / 'helpers/OpenCommanderHelper.exe'), name]
        return [sys.executable, str(Path(__file__).with_name(name + '.py'))]
    return ['/usr/bin/python3', str(Path(__file__).with_name(name + '.py'))]


def initialize():
    if not WINDOWS:
        return
    # Match Linux's bundled FFmpeg codecs. Software decoding avoids driver/HEVC
    # hardware probing problems and the native backend's seek/resume failures.
    # Explicit environment overrides remain available for tested hardware.
    os.environ.setdefault('QT_MEDIA_BACKEND', 'ffmpeg')
    os.environ.setdefault('QT_FFMPEG_DECODING_HW_DEVICE_TYPES', ',')
    os.environ.setdefault('QT_FFMPEG_ENCODING_HW_DEVICE_TYPES', ',')
    # Never resolve this DLL against the current directory or an untrusted PATH.
    bundled = Path(getattr(sys, '_MEIPASS', Path(__file__).parent)) / 'archive.dll'
    system = Path(os.environ.get('SystemRoot', r'C:\Windows')) / 'System32/archiveint.dll'
    if 'LIBARCHIVE' not in os.environ:
        os.environ['LIBARCHIVE'] = str(bundled if bundled.is_file() else system)
    # Child tools must not flash console windows from the GUI executable.
    import subprocess
    original = subprocess.Popen
    if not getattr(original, '_opencommander', False):
        class HiddenProcess(original):
            _opencommander = True

            def __init__(self, *args, **kwargs):
                kwargs['creationflags'] = kwargs.get('creationflags', 0) | subprocess.CREATE_NO_WINDOW
                if kwargs.get('text') or kwargs.get('universal_newlines'):
                    kwargs.setdefault('encoding', 'utf-8')
                super().__init__(*args, **kwargs)
        subprocess.Popen = HiddenProcess


def is_link(path):
    return path.is_symlink() or (WINDOWS and path.is_junction())


def publication_identity(path):
    """Identify a local file or directory across rename, including inode reuse."""
    if sys.platform == 'linux':
        import ctypes
        import struct

        statx = getattr(ctypes.CDLL(None), 'statx', None)
        if statx is None:
            return None
        mask = 0x901  # STATX_TYPE | STATX_INO | STATX_BTIME
        data = (ctypes.c_uint64 * 32)()  # Aligned 256-byte Linux statx structure.
        if statx(-100, os.fsencode(path), 0x100, mask, ctypes.byref(data)) != 0:  # AT_FDCWD, AT_SYMLINK_NOFOLLOW
            return None
        if struct.unpack_from('=I', data)[0] & mask != mask:
            return None
        mode, inode = struct.unpack_from('=H2xQ', data, 28)
        seconds, nanoseconds = struct.unpack_from('=qI', data, 80)  # stx_btime
        major, minor = struct.unpack_from('=II', data, 136)  # stx_dev_major/minor
        device = os.makedev(major, minor)
        created = seconds * 1_000_000_000 + nanoseconds
    else:
        try:
            info = path.lstat()
        except FileNotFoundError:
            return None
        if is_link(path):
            return None
        device, inode, mode = info.st_dev, info.st_ino, info.st_mode
        created = getattr(info, 'st_birthtime_ns', None)
        if created is None and hasattr(info, 'st_birthtime'):
            created = round(info.st_birthtime * 1_000_000_000)
    if (stat.S_ISDIR(mode) or stat.S_ISREG(mode)) and inode and created:
        return [device, inode, created]
    return None


def native_path(path):
    """Use Windows extended paths without requiring a machine-wide policy."""
    if not WINDOWS:
        return Path(path)
    value = os.path.abspath(path)
    if value.startswith('\\\\?\\'):
        return Path(value)
    if value.startswith('\\\\'):
        return Path('\\\\?\\UNC\\' + value[2:])
    return Path('\\\\?\\' + value)


def component_units(name, *, utf16=False):
    if utf16:
        return len(name.encode('utf-16-le', errors='surrogatepass')) // 2
    return len(os.fsencode(name))


def local_component_budget(directory, mount):
    from .filesystem import NTFS_FUSE, block_properties, remote_location
    from .provider_mounts import managed, portable

    if managed(directory) or portable(directory) or remote_location(directory):
        return None
    try:
        if WINDOWS:
            from .windows_native import component_limit
            limit = component_limit(directory)
            utf16 = True
        else:
            filesystem = mount.get('filesystem')
            if filesystem == 'fuseblk' and mount.get('device'):
                filesystem = block_properties(mount['device']).get('ID_FS_TYPE')
            # Linux FAT and exFAT can report an expanded byte capacity via
            # pathconf. Their on-disk components are limited in UTF-16 units.
            utf16 = filesystem in ('exfat', 'vfat', 'ntfs', 'ntfs3', *NTFS_FUSE)
            limit = 255 if utf16 else os.pathconf(directory, 'PC_NAME_MAX')
    except (OSError, ValueError):
        return None
    return (limit, utf16) if limit > 0 else None


def local_name_budget(directory):
    if sys.platform != 'linux':
        return None
    from .transfer_store import mount_identity
    mount = mount_identity(directory)
    return local_component_budget(directory, mount) if mount else None


def validate_component(name, *, budget=None):
    if WINDOWS or (budget and budget[1]):
        from pathlib import PureWindowsPath
        if (PureWindowsPath(name).is_reserved() or name.endswith((' ', '.')) or
                any(c in '<>:"/\\|?*' or ord(c) < 32 for c in name)):
            from .operations import SafetyError
            raise SafetyError('Ungültiger Windows-Dateiname / Invalid Windows filename: ' + name)
    if budget and component_units(name, utf16=budget[1]) > budget[0]:
        from .operations import SafetyError
        raise SafetyError('Dateiname zu lang / Filename too long: ' + name)


def canonical_path(path):
    """Resolve local aliases without GetFinalPathNameByHandle on WinFsp volumes.

    WinFsp directory mounts can support normal I/O while Windows rejects final
    path queries with ERROR_UNRECOGNIZED_VOLUME. Preserve the registered provider
    namespace and resolve only its local ancestors for containment checks.
    """
    if not WINDOWS:
        return Path(path).resolve()
    from .windows_native import lexical_remote_location as remote_location
    path = Path(os.path.abspath(path))
    for _ in range(32):
        prefix = Path(path.anchor)
        if remote_location(prefix):
            return path
        for index, part in enumerate(path.parts[1:], 1):
            prefix /= part
            if remote_location(prefix):
                return prefix.joinpath(*path.parts[index + 1:])
            if prefix.is_symlink() or prefix.is_junction():
                destination = os.readlink(prefix)
                if destination.startswith('\\\\?\\UNC\\'):
                    destination = '\\\\' + destination[8:]
                elif destination.startswith(('\\\\?\\', '\\??\\')):
                    destination = destination[4:]
                target = Path(destination)
                if not target.is_absolute():
                    target = prefix.parent / target
                path = Path(os.path.abspath(target.joinpath(*path.parts[index + 1:])))
                break
        else:
            return path
    from .operations import SafetyError
    raise SafetyError('Zyklische Verknüpfung / Cyclic path alias: ' + str(path))
