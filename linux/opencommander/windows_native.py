"""Windows APIs; remote reads run in a killable helper, never on the GUI thread."""
import json
import hashlib
from contextlib import contextmanager, ExitStack
import os
from pathlib import Path, PureWindowsPath
import stat
import subprocess
import sys
import time
from threading import Thread
import ctypes
from ctypes import wintypes
import functools
import pywintypes


# Missing drive/path, not-ready, no-media, and device-disconnected results.
# Access denied and sharing violations never prove successful safe removal.
_REMOVED_MEDIA_ERRORS = frozenset((2, 3, 15, 21, 1112, 1167))


@functools.lru_cache(maxsize=1)
def _sync_root_query():
    try:
        query = ctypes.WinDLL('CldApi.dll').CfGetSyncRootInfoByPath
    except (OSError, AttributeError):
        return None
    query.argtypes = (wintypes.LPCWSTR, ctypes.c_int, ctypes.c_void_p, wintypes.DWORD,
                      ctypes.POINTER(wintypes.DWORD))
    query.restype = ctypes.c_long
    return query


def registered_sync_item(path):
    """Detect Cloud Files membership without reading or hydrating a file."""
    path = Path(path)
    if not path.is_absolute() or path.anchor.startswith('\\\\') or remote_location(path):
        return False
    query = _sync_root_query()
    if query is not None:
        file_id = ctypes.c_int64()
        # CF_SYNC_ROOT_INFO_BASIC returns the sync root's file ID.
        if query(str(path), 0, ctypes.byref(file_id), ctypes.sizeof(file_id), None) == 0:
            return True
    try:
        tag = path.lstat().st_reparse_tag
    except (OSError, AttributeError):
        return False
    # IO_REPARSE_TAG_CLOUD and CLOUD_1 through CLOUD_F.
    return (tag & ~0xF000) == 0x9000001A


def replace_history_file(source, destination):
    from winerror import ERROR_ACCESS_DENIED, ERROR_LOCK_VIOLATION, ERROR_SHARING_VIOLATION

    # MoveFileEx can report access denied while a reader omits FILE_SHARE_DELETE.
    retryable = (ERROR_ACCESS_DENIED, ERROR_SHARING_VIOLATION, ERROR_LOCK_VIOLATION)
    for delay in (.025, .05, .1, .2, .2, .2):
        try:
            os.replace(source, destination)
            return
        except OSError as error:
            if getattr(error, 'winerror', None) not in retryable:
                raise
            time.sleep(delay)
    os.replace(source, destination)


class _JobBasicLimits(ctypes.Structure):
    _fields_ = [('process_time', ctypes.c_int64), ('job_time', ctypes.c_int64),
                ('flags', wintypes.DWORD), ('working_set_min', ctypes.c_size_t),
                ('working_set_max', ctypes.c_size_t), ('active_process_limit', wintypes.DWORD),
                ('affinity', ctypes.c_size_t), ('priority_class', wintypes.DWORD),
                ('scheduling_class', wintypes.DWORD)]


class _JobExtendedLimits(ctypes.Structure):
    _fields_ = [('basic', _JobBasicLimits), ('io_counters', ctypes.c_uint64 * 6),
                ('process_memory_limit', ctypes.c_size_t), ('job_memory_limit', ctypes.c_size_t),
                ('peak_process_memory', ctypes.c_size_t), ('peak_job_memory', ctypes.c_size_t)]


@contextmanager
def owned_oauth_process(command, **options):
    """Release the sign-in helper even when the application is terminated."""
    kernel = ctypes.WinDLL('kernel32', use_last_error=True)
    create_job = kernel.CreateJobObjectW
    create_job.argtypes = [ctypes.c_void_p, wintypes.LPCWSTR]
    create_job.restype = wintypes.HANDLE
    set_job = kernel.SetInformationJobObject
    set_job.argtypes = [wintypes.HANDLE, ctypes.c_int, ctypes.c_void_p, wintypes.DWORD]
    set_job.restype = wintypes.BOOL
    assign = kernel.AssignProcessToJobObject
    assign.argtypes = [wintypes.HANDLE, wintypes.HANDLE]
    assign.restype = wintypes.BOOL
    close = kernel.CloseHandle
    close.argtypes = [wintypes.HANDLE]
    close.restype = wintypes.BOOL
    job = create_job(None, None)
    if not job:
        raise ctypes.WinError(ctypes.get_last_error())
    try:
        limits = _JobExtendedLimits()
        limits.basic.flags = 0x2000  # JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
        if not set_job(job, 9, ctypes.byref(limits), ctypes.sizeof(limits)):  # JobObjectExtendedLimitInformation
            raise ctypes.WinError(ctypes.get_last_error())
        with subprocess.Popen(command, **options) as process:
            try:
                # Popen retains the original process handle, so a recycled PID cannot be attached.
                if not assign(job, int(process._handle)):
                    assignment_error = ctypes.get_last_error()
                    if process.poll() is None:
                        raise ctypes.WinError(assignment_error)
                yield process
            finally:
                if process.poll() is None:
                    process.kill()
    finally:
        close(job)


class _FileInformation(ctypes.Structure):
    _fields_ = [('attributes', wintypes.DWORD), ('created', wintypes.FILETIME),
                ('accessed', wintypes.FILETIME), ('written', wintypes.FILETIME),
                ('volume', wintypes.DWORD), ('size_high', wintypes.DWORD),
                ('size_low', wintypes.DWORD), ('links', wintypes.DWORD),
                ('index_high', wintypes.DWORD), ('index_low', wintypes.DWORD)]


def _file_information(handle):
    # Keep FILETIME raw. PyWin32's datetime conversion can enumerate the
    # time-zone registry on the first file open in a Qt worker.
    query = ctypes.WinDLL('kernel32', use_last_error=True).GetFileInformationByHandle
    query.argtypes = [wintypes.HANDLE, ctypes.POINTER(_FileInformation)]
    query.restype = wintypes.BOOL
    info = _FileInformation()
    if not query(int(handle), ctypes.byref(info)):
        raise ctypes.WinError(ctypes.get_last_error())
    return info


def native_errors(callback):
    @functools.wraps(callback)
    def call(*args, **kwargs):
        try:
            return callback(*args, **kwargs)
        except pywintypes.error as error:
            raise ctypes.WinError(error.winerror) from None
    return call


def _named_stream_path(path, name):
    from .operations import SafetyError
    from .platform_support import native_path

    if not name or any(char in '\\/:*?"<>|' or ord(char) < 32 for char in name):
        raise SafetyError('Ungültiger Dateidatenstrom / Invalid named data stream')
    return Path(f'{native_path(path)}:{name}:$DATA')


def _named_stream_sizes(path):
    from ctypes import wintypes
    from winerror import (ERROR_HANDLE_EOF, ERROR_INVALID_FUNCTION, ERROR_INVALID_PARAMETER,
                          ERROR_NOT_SUPPORTED, ERROR_NO_SYSTEM_RESOURCES, ERROR_BAD_NET_RESP)
    from .operations import SafetyError
    from .platform_support import native_path
    from .provider_mounts import managed

    if managed(path):
        return {}  # These file gateways do not expose Windows data streams.

    class StreamData(ctypes.Structure):
        _fields_ = [('size', ctypes.c_longlong), ('name', wintypes.WCHAR * 296)]

    kernel = ctypes.WinDLL('kernel32', use_last_error=True)
    first, advance, close = kernel.FindFirstStreamW, kernel.FindNextStreamW, kernel.FindClose
    first.argtypes = [wintypes.LPCWSTR, ctypes.c_int, ctypes.POINTER(StreamData), wintypes.DWORD]
    first.restype = wintypes.HANDLE
    advance.argtypes = [wintypes.HANDLE, ctypes.POINTER(StreamData)]
    advance.restype = wintypes.BOOL
    close.argtypes = [wintypes.HANDLE]
    close.restype = wintypes.BOOL

    data = StreamData()
    handle = first(str(native_path(path)), 0, ctypes.byref(data), 0)
    if handle == ctypes.c_void_p(-1).value:
        error = ctypes.get_last_error()
        if error in (ERROR_HANDLE_EOF, ERROR_INVALID_FUNCTION, ERROR_INVALID_PARAMETER, ERROR_NOT_SUPPORTED):
            return {}
        if error in (ERROR_NO_SYSTEM_RESOURCES, ERROR_BAD_NET_RESP):
            import win32api
            from win32con import FILE_NAMED_STREAMS
            from .operations import windows_smb_share
            from .platform_support import has_webdav_unc_root

            share = windows_smb_share(path)
            if share and (has_webdav_unc_root(share) or error == ERROR_BAD_NET_RESP):
                # Some SMB servers and WebClient reject enumeration. Only accept
                # this when the same share explicitly advertises no streams.
                try:
                    volume_flags = win32api.GetVolumeInformation(path.anchor)[3]
                except (OSError, pywintypes.error):
                    pass
                else:
                    if not volume_flags & FILE_NAMED_STREAMS and windows_smb_share(path) == share:
                        return {}
        raise ctypes.WinError(error)
    sizes = {}
    folded = set()
    try:
        while True:
            if data.name != '::$DATA':
                if not data.name.startswith(':') or not data.name.endswith(':$DATA') or data.size < 0:
                    raise SafetyError('Unbekannter Dateidatenstrom / Unsupported named data stream')
                name = data.name[1:-6]
                _named_stream_path(path, name)
                if name.casefold() in folded:
                    raise SafetyError('Mehrdeutiger Dateidatenstrom / Ambiguous named data stream')
                folded.add(name.casefold())
                sizes[name] = data.size
            if not advance(handle, ctypes.byref(data)):
                error = ctypes.get_last_error()
                if error != ERROR_HANDLE_EOF:
                    raise ctypes.WinError(error)
                return sizes
    finally:
        close(handle)


def named_stream_proof(path, check=None):
    from .operations import SafetyError

    sizes = _named_stream_sizes(path)
    proof = {}
    for name, size in sizes.items():
        digest = hashlib.sha256()
        count = 0
        with _named_stream_path(path, name).open('rb') as stream:
            for block in iter(lambda: stream.read(1024 * 1024), b''):
                if check:
                    check()
                count += len(block)
                digest.update(block)
        if count != size:
            raise SafetyError(f'Dateidatenstrom geändert / Named data stream changed: {path}')
        proof[name] = [size, digest.hexdigest()]
    if sizes and _named_stream_sizes(path) != sizes:
        raise SafetyError(f'Dateidatenströme geändert / Named data streams changed: {path}')
    return proof


def verify_named_streams(path, expected, check=None):
    from .operations import SafetyError

    if named_stream_proof(path, check) != expected:
        raise SafetyError(f'Dateidatenströme stimmen nicht überein / Named data streams do not match: {path}')


def copy_named_streams(source, target, expected, check):
    from .operations import SafetyError
    from .platform_support import is_link

    if not expected:
        return
    if is_link(source) or is_link(target):
        raise SafetyError(f'Datei durch Verknüpfung ersetzt / File replaced by a link: {source}')
    verify_named_streams(source, expected, check)
    existing = _named_stream_sizes(target)
    if existing.keys() - expected.keys():
        raise SafetyError(f'Unerwartete Dateidatenströme im Zwischenstand / Unexpected named streams in staging: {target}')
    for name, (size, expected_digest) in expected.items():
        check()
        checksum = hashlib.sha256()
        remaining = size
        destination = _named_stream_path(target, name)
        with _named_stream_path(source, name).open('rb') as inp:
            if name in existing:
                with destination.open('rb') as partial:
                    for block in iter(lambda: partial.read(1024 * 1024), b''):
                        check()
                        remaining -= len(block)
                        if remaining < 0 or inp.read(len(block)) != block:
                            raise SafetyError(f'Dateidatenstrom im Zwischenstand geändert / Partial named stream changed: {target}')
                        checksum.update(block)
            if remaining or name not in existing:
                try:
                    with destination.open('ab' if name in existing else 'xb') as out:
                        while remaining:
                            check()
                            block = inp.read(min(remaining, 1024 * 1024))
                            if not block:
                                break
                            checksum.update(block)
                            out.write(block)
                            remaining -= len(block)
                        out.flush()
                        os.fsync(out.fileno())
                except OSError as error:
                    raise SafetyError(f'Zieldatenstrom konnte nicht gespeichert werden / Cannot save named stream at destination: {target}: {error}') from error
            if remaining or inp.read(1) or checksum.hexdigest() != expected_digest:
                raise SafetyError(f'Quelldatenstrom geändert / Source named stream changed: {source}')
    verify_named_streams(target, expected, check)


def ssh_agent_available():
    """Detect the Windows agents supported by the bundled SFTP backend."""
    import win32gui
    import win32pipe
    if win32gui.FindWindow('Pageant', 'Pageant'):
        return True
    try:
        win32pipe.WaitNamedPipe(r'\\.\pipe\openssh-ssh-agent', 1)
    except pywintypes.error as error:
        # A busy or protected pipe still signals an existing agent.
        return error.winerror not in (2, 3)
    return True


def drive_roots():
    import win32api
    return [Path(root) for root in win32api.GetLogicalDriveStrings().split('\0') if root]


def lexical_remote_location(path):
    import win32file
    from .provider_mounts import managed
    path = Path(os.path.abspath(path))
    drive = path.drive
    if drive.startswith('\\\\?\\'):
        if drive.casefold().startswith('\\\\?\\unc\\'):
            return True
        if drive.endswith(':'):
            path = Path(str(path)[4:])
        else:
            return win32file.GetDriveType(path.anchor) == 4
    return managed(path) or path.drive.startswith('\\\\') or win32file.GetDriveType(path.anchor) == 4


def remote_location(path):
    from .platform_support import canonical_path
    return lexical_remote_location(canonical_path(path))


def local_directory_entries(directory, hidden=False, cancel=None):
    """Read local directory metadata without requesting DOS short names."""
    from ctypes import wintypes
    from winerror import ERROR_FILE_NOT_FOUND, ERROR_NO_MORE_FILES
    from .filesystem import Entry
    from .platform_support import native_path

    class FindData(ctypes.Structure):
        _fields_ = [('attributes', wintypes.DWORD), ('created', wintypes.FILETIME),
                    ('accessed', wintypes.FILETIME), ('modified', wintypes.FILETIME),
                    ('size_high', wintypes.DWORD), ('size_low', wintypes.DWORD),
                    ('tag', wintypes.DWORD), ('reserved', wintypes.DWORD),
                    ('name', wintypes.WCHAR * 260), ('short_name', wintypes.WCHAR * 14)]

    kernel = ctypes.WinDLL('kernel32', use_last_error=True)
    find = kernel.FindFirstFileExW
    find.argtypes = [wintypes.LPCWSTR, ctypes.c_int, ctypes.POINTER(FindData),
                     ctypes.c_int, ctypes.c_void_p, wintypes.DWORD]
    find.restype = wintypes.HANDLE
    advance = kernel.FindNextFileW
    advance.argtypes = [wintypes.HANDLE, ctypes.POINTER(FindData)]
    advance.restype = wintypes.BOOL
    close = kernel.FindClose
    close.argtypes = [wintypes.HANDLE]
    close.restype = wintypes.BOOL

    if cancel is not None and cancel.is_set():
        return []
    result = FindData()
    # FindExInfoBasic skips short names. FindExSearchNameMatch includes files and folders.
    handle = find(str(native_path(directory) / '*'), 1, ctypes.byref(result), 0, None, 0)
    if handle == ctypes.c_void_p(-1).value:
        code = ctypes.get_last_error()
        if code == ERROR_FILE_NOT_FOUND and native_path(directory).is_dir():
            return []
        raise OSError(0, ctypes.FormatError(code).strip(), str(directory), code)

    rows = []
    try:
        while True:
            if cancel is not None and cancel.is_set():
                return []
            name = result.name
            attributes = result.attributes
            if name not in ('.', '..') and (hidden or not (name.startswith('.') or attributes & stat.FILE_ATTRIBUTE_HIDDEN)):
                path = directory / name
                is_directory = bool(attributes & stat.FILE_ATTRIBUTE_DIRECTORY)
                size = result.size_high << 32 | result.size_low
                ticks = result.modified.dwHighDateTime << 32 | result.modified.dwLowDateTime
                modified = (ticks - 116444736000000000) / 10_000_000
                link = False
                if attributes & stat.FILE_ATTRIBUTE_REPARSE_POINT:
                    link = result.tag in (stat.IO_REPARSE_TAG_SYMLINK, stat.IO_REPARSE_TAG_MOUNT_POINT)
                    # A symlink's type follows its target in the ordinary listing.
                    # Look up only such entries rather than reopening every file.
                    try:
                        local = native_path(path)
                        info = local.lstat()
                        size, modified = info.st_size, info.st_mtime
                        if result.tag == stat.IO_REPARSE_TAG_SYMLINK:
                            is_directory = local.is_dir()
                    except FileNotFoundError:
                        pass  # A concurrently removed link is skipped below.
                        path = None
                    except PermissionError as error:
                        rows.append(Entry(name, path, False, error=str(error)))
                        path = None
                if path is not None:
                    rows.append(Entry(name, path, is_directory, size, modified, link))
            if not advance(handle, ctypes.byref(result)):
                code = ctypes.get_last_error()
                if code != ERROR_NO_MORE_FILES:
                    raise OSError(0, ctypes.FormatError(code).strip(), str(directory), code)
                return rows
    finally:
        close(handle)


@native_errors
def thumbnail_versions(directory, names, cancel, *, smb=False):
    """Read file IDs and change times in batches, without opening individual images."""
    from ctypes import wintypes
    import win32con
    import win32file
    from winerror import ERROR_NO_MORE_FILES
    from .platform_support import native_path

    fields = [('next_offset', wintypes.DWORD), ('index', wintypes.DWORD),
              ('created', ctypes.c_int64), ('accessed', ctypes.c_int64),
              ('written', ctypes.c_int64), ('changed', ctypes.c_int64),
              ('size', ctypes.c_int64), ('allocation', ctypes.c_int64),
              ('attributes', wintypes.DWORD), ('name_bytes', wintypes.DWORD),
              ('ea_size', wintypes.DWORD)]

    class FileIdBothDirInfo(ctypes.Structure):
        _fields_ = fields + [('short_length', ctypes.c_byte), ('short_name', wintypes.WCHAR * 12),
                             ('file_id', ctypes.c_uint64), ('name', wintypes.WCHAR)]

    class FileIdExtdDirInfo(ctypes.Structure):
        _fields_ = fields + [('reparse_tag', wintypes.DWORD), ('file_id', ctypes.c_ubyte * 16),
                             ('name', wintypes.WCHAR)]

    kernel = ctypes.WinDLL('kernel32', use_last_error=True)
    query = kernel.GetFileInformationByHandleEx
    query.argtypes = [wintypes.HANDLE, ctypes.c_int, ctypes.c_void_p, wintypes.DWORD]
    query.restype = wintypes.BOOL
    handle = win32file.CreateFile(str(native_path(directory)), 1,  # FILE_LIST_DIRECTORY
                                  win32con.FILE_SHARE_READ | win32con.FILE_SHARE_WRITE | win32con.FILE_SHARE_DELETE,
                                  None, win32con.OPEN_EXISTING, win32con.FILE_FLAG_BACKUP_SEMANTICS, None)
    try:
        volume = _file_information(handle).volume
        info_class, info_type = (10, FileIdBothDirInfo) if smb else (19, FileIdExtdDirInfo)
        remaining = set(names)
        versions = {}
        buffer = ctypes.create_string_buffer(64 * 1024)
        while remaining and not cancel.is_set():
            if not query(int(handle), info_class, buffer, len(buffer)):
                error = ctypes.get_last_error()
                if error == ERROR_NO_MORE_FILES:
                    break
                raise ctypes.WinError(error)
            offset = 0
            while True:
                row = info_type.from_buffer(buffer, offset)
                name = ctypes.wstring_at(ctypes.addressof(row) + info_type.name.offset,
                                         row.name_bytes // ctypes.sizeof(wintypes.WCHAR))
                if name in remaining:
                    remaining.remove(name)
                    # A reparse point identifies the link, not its visible target.
                    if smb and not row.attributes & stat.FILE_ATTRIBUTE_REPARSE_POINT and row.file_id:
                        versions[name] = (row.file_id, row.created, row.size, row.changed, row.written)
                    elif not smb and not row.reparse_tag and row.changed and any(row.file_id):
                        versions[name] = (volume, bytes(row.file_id), row.created, row.changed)
                if not row.next_offset:
                    break
                offset += row.next_offset
        return versions
    finally:
        handle.Close()


def explain_volume_write_error(path, error):
    """Distinguish a confirmed read-only volume from an ordinary ACL denial."""
    import win32api
    import win32con
    import win32file
    from winerror import ERROR_ACCESS_DENIED, ERROR_WRITE_PROTECT
    from .operations import SafetyError
    from .platform_support import canonical_path

    if getattr(error, 'winerror', None) != ERROR_ACCESS_DENIED:
        return error
    try:
        parent = canonical_path(Path(path).parent)
        if lexical_remote_location(parent):
            return error
        volume = win32file.GetVolumePathName(str(parent))
        flags = win32api.GetVolumeInformation(volume)[3]
    except (OSError, pywintypes.error, SafetyError):
        return error
    if flags & win32con.FILE_READ_ONLY_VOLUME:
        message = ctypes.FormatError(ERROR_WRITE_PROTECT).strip()
        return OSError(0, message, error.filename or str(path), ERROR_WRITE_PROTECT)
    return error


def mount_identity(path):
    import win32api
    import win32file
    from .provider_mounts import _roots, mount_namespace_path
    path = mount_namespace_path(path)
    for root in sorted(_roots, key=lambda p: len(p.parts), reverse=True):
        if root == path or root in path.parents:
            # Check the mount itself, never silently use its underlying C: volume.
            if not root.is_mount() and not root.is_junction():
                return None
            from .cloud_binding import mount_generation

            try:
                generation = mount_generation(root)
            except (OSError, ValueError, RuntimeError):
                return None
            identity = dict(root=str(root), filesystem='fuse.rclone', device=str(root))
            if generation is not None:
                identity['cloud_binding'] = generation
            return identity
    root = path.anchor
    if str(path).startswith('\\\\'):
        return dict(root=root, filesystem='smb', device=root.casefold())
    if win32file.GetDriveType(root) == 4:
        from .operations import windows_smb_share
        share = windows_smb_share(path)
        if share:
            return dict(root=root, filesystem='smb', device=share)
        return None
    try:
        info = win32api.GetVolumeInformation(root)
        return dict(root=root, filesystem=info[4], device=str(info[1]))
    except (OSError, pywintypes.error):
        return None


@native_errors
def open_regular(path, flags, *, uncached=False):
    """Open without following final reparse points or truncating before validation."""
    import msvcrt
    import win32con
    import win32file
    from .operations import SafetyError
    writing = bool(flags & (os.O_WRONLY | os.O_RDWR))
    attributes = 0x00200000  # FILE_FLAG_OPEN_REPARSE_POINT
    if uncached:
        attributes |= win32con.FILE_FLAG_NO_BUFFERING
    handle = win32file.CreateFile(str(path), win32con.GENERIC_WRITE if writing else win32con.GENERIC_READ,
                                 win32con.FILE_SHARE_READ | win32con.FILE_SHARE_WRITE | win32con.FILE_SHARE_DELETE,
                                 None, win32con.OPEN_EXISTING, attributes, None)
    try:
        info = _file_information(handle)
        name_surrogate = False
        if info.attributes & win32con.FILE_ATTRIBUTE_REPARSE_POINT:
            class AttributeTag(ctypes.Structure):
                _fields_ = [('attributes', wintypes.DWORD), ('tag', wintypes.DWORD)]
            data = AttributeTag()
            kernel = ctypes.WinDLL('kernel32', use_last_error=True)
            query = kernel.GetFileInformationByHandleEx
            query.argtypes = [wintypes.HANDLE, ctypes.c_int, ctypes.c_void_p, wintypes.DWORD]
            query.restype = wintypes.BOOL
            if not query(int(handle), 9, ctypes.byref(data), ctypes.sizeof(data)):
                raise ctypes.WinError(ctypes.get_last_error())
            name_surrogate = bool(data.tag & 0x20000000)
        if info.attributes & win32con.FILE_ATTRIBUTE_DIRECTORY or name_surrogate:
            raise SafetyError('Keine reguläre Datei / Not a regular file: ' + str(path))
        fd = msvcrt.open_osfhandle(handle.Detach(), flags & (os.O_RDONLY | os.O_WRONLY | os.O_RDWR | os.O_APPEND) | os.O_BINARY)
        try:
            if flags & os.O_TRUNC:
                os.ftruncate(fd, 0)
            if flags & os.O_APPEND:
                os.lseek(fd, 0, os.SEEK_END)
        except BaseException:
            os.close(fd)
            raise
        return fd
    finally:
        handle.Close()


def _file_basic_information(handle):
    from ctypes import wintypes

    class BasicInfo(ctypes.Structure):
        _fields_ = [('created', ctypes.c_int64), ('accessed', ctypes.c_int64), ('written', ctypes.c_int64),
                    ('changed', ctypes.c_int64), ('attributes', wintypes.DWORD)]

    query = ctypes.WinDLL('kernel32', use_last_error=True).GetFileInformationByHandleEx
    query.argtypes = [wintypes.HANDLE, ctypes.c_int, ctypes.c_void_p, wintypes.DWORD]
    query.restype = wintypes.BOOL
    data = BasicInfo()
    if not query(handle, 0, ctypes.byref(data), ctypes.sizeof(data)):  # FileBasicInfo
        raise ctypes.WinError(ctypes.get_last_error())
    return data


def file_change_time(fd):
    """Read the Windows metadata change time from the verified open file."""
    import msvcrt

    return _file_basic_information(msvcrt.get_osfhandle(fd)).changed


def smb_thumbnail_stamp(fd):
    """Read the identity and version from the open SMB file itself."""
    import msvcrt

    handle = msvcrt.get_osfhandle(fd)
    data = _file_basic_information(handle)
    info = _file_information(handle)
    identity = info.index_high << 32 | info.index_low
    return identity, data.created, (info.size_high << 32) | info.size_low, data.changed, data.written


def uncached_blocks(fd, check=None):
    """Read an unbuffered handle into a sector-aligned buffer."""
    from ctypes import wintypes
    import mmap
    import msvcrt
    from winerror import ERROR_HANDLE_EOF

    read = ctypes.WinDLL('kernel32', use_last_error=True).ReadFile
    read.argtypes = [wintypes.HANDLE, ctypes.c_void_p, wintypes.DWORD,
                     ctypes.POINTER(wintypes.DWORD), ctypes.c_void_p]
    read.restype = wintypes.BOOL
    block_size = 1024 * 1024
    handle = msvcrt.get_osfhandle(fd)
    with mmap.mmap(-1, block_size) as buffer:
        address = ctypes.addressof(ctypes.c_char.from_buffer(buffer))
        size = wintypes.DWORD()
        while True:
            if check:
                check()
            if not read(handle, address, block_size, ctypes.byref(size), None):
                error = ctypes.get_last_error()
                if error != ERROR_HANDLE_EOF:
                    raise ctypes.WinError(error)
                return
            if size.value:
                yield buffer[:size.value]
            if size.value < block_size:
                return


def uncached_digest(path, initial, check, *, provider_identity=False, progress=None):
    """Hash a newly opened payload without reusing cached SMB data."""
    from hashlib import sha256
    from .operations import SafetyError, VerificationTimeChanged

    digest = sha256()
    count = 0
    if check:
        check()
    fd = open_regular(path, os.O_RDONLY, uncached=True)
    try:
        opened = os.fstat(fd)
        same_file = (initial.st_dev == opened.st_dev if provider_identity else os.path.samestat(initial, opened))
        if not same_file or opened.st_size != initial.st_size:
            raise SafetyError(f'File changed while opening uncached verification: {path}')
        if not provider_identity and opened.st_mtime_ns != initial.st_mtime_ns:
            raise VerificationTimeChanged(f'File changed while opening uncached verification: {path}')
        for block in uncached_blocks(fd, check):
            count += len(block)
            digest.update(block)
            if progress:
                progress(len(block), path.name)
        if check:
            check()
        if count != initial.st_size:
            raise SafetyError(f'File size changed during uncached verification: {path}')
    finally:
        os.close(fd)
    return digest.hexdigest()


@contextmanager
def locked_undo_backup(path, check=None, *, cleanup_stage=False):
    """Hash and publish the same NTFS file while denying other writes and renames."""
    from ctypes import wintypes
    from hashlib import sha256
    import win32con
    import win32file
    from .platform_support import native_path

    class RenameInfo(ctypes.Structure):
        _fields_ = [('flags', wintypes.DWORD), ('root', wintypes.HANDLE),
                    ('name_length', wintypes.DWORD), ('name', wintypes.WCHAR * 1)]

    @native_errors
    def open_backup():
        return win32file.CreateFile(str(native_path(path)), win32con.GENERIC_READ | win32con.DELETE,
                                    win32con.FILE_SHARE_READ, None, win32con.OPEN_EXISTING,
                                    0x00200000, None)  # FILE_FLAG_OPEN_REPARSE_POINT

    with ExitStack() as cleanup:
        handle = open_backup()
        cleanup.callback(handle.Close)
        @native_errors
        def backup_proof():
            info = _file_information(handle)
            if info.attributes & (win32con.FILE_ATTRIBUTE_DIRECTORY | win32con.FILE_ATTRIBUTE_REPARSE_POINT):
                raise OSError('Undo backup is no longer a regular file')
            volume_serial, file_index_high, file_index_low = info.volume, info.index_high, info.index_low
            digest = sha256()
            while True:
                if check:
                    check()
                _, data = win32file.ReadFile(handle, 1024 * 1024)
                if not data:
                    return {'digest': digest.hexdigest(),
                            'identity': [volume_serial, file_index_high, file_index_low]}
                digest.update(data)

        def restore(target):
            # Pin the private directory before moving its last file out. The
            # handle prevents a rename while cleanup still refers to the directory.
            stage_handle = None
            if cleanup_stage:
                import ntsecuritycon
                try:
                    stage = win32file.CreateFile(
                        str(native_path(path.parent)), win32con.DELETE | ntsecuritycon.FILE_READ_ATTRIBUTES,
                        win32con.FILE_SHARE_READ | win32con.FILE_SHARE_WRITE,
                        None, win32con.OPEN_EXISTING,
                        win32con.FILE_FLAG_BACKUP_SEMANTICS | 0x00200000, None,
                    )
                    cleanup.callback(stage.Close)
                    attributes = _file_information(stage).attributes
                except (OSError, pywintypes.error):
                    pass  # Restoring the original does not require cleanup access.
                else:
                    if (attributes & win32con.FILE_ATTRIBUTE_DIRECTORY
                            and not attributes & win32con.FILE_ATTRIBUTE_REPARSE_POINT):
                        stage_handle = stage

            name = str(native_path(target)).encode('utf-16-le')
            buffer = ctypes.create_string_buffer(RenameInfo.name.offset + len(name) + 2)
            info = RenameInfo.from_buffer(buffer)
            info.name_length = len(name)
            ctypes.memmove(ctypes.addressof(buffer) + RenameInfo.name.offset, name, len(name))
            set_info = ctypes.WinDLL('kernel32', use_last_error=True).SetFileInformationByHandle
            set_info.argtypes = [wintypes.HANDLE, ctypes.c_int, ctypes.c_void_p, wintypes.DWORD]
            set_info.restype = wintypes.BOOL
            if not set_info(int(handle), 3, buffer, len(buffer)):  # FileRenameInfo, without replacement
                raise ctypes.WinError(ctypes.get_last_error())
            if stage_handle is not None:
                # NTFS refuses deletion if the directory contains anything else.
                disposition = wintypes.DWORD(1)  # FILE_DISPOSITION_DELETE
                set_info(int(stage_handle), 21, ctypes.byref(disposition), ctypes.sizeof(disposition))

        yield backup_proof(), restore


def folder_identity(path, info):
    if not stat.S_ISDIR(info.st_mode) or not info.st_ino:
        return None
    if info.st_file_attributes & stat.FILE_ATTRIBUTE_REPARSE_POINT:
        return None
    import win32api
    import win32file
    try:
        volume = win32file.GetVolumePathName(str(path))
        filesystem = win32api.GetVolumeInformation(volume)[4].casefold()
    except (OSError, pywintypes.error):
        filesystem = ''
    if filesystem in ('fuse-rclone', 'fuse.rclone'):
        # rclone may assign fresh directory IDs after its metadata cache expires.
        # The reported creation time can still distinguish some replacements.
        return [info.st_dev, info.st_birthtime_ns]
    return [info.st_dev, info.st_ino, info.st_birthtime_ns]


def _file_volume_information(handle):
    query = ctypes.WinDLL('kernel32', use_last_error=True).GetVolumeInformationByHandleW
    query.argtypes = [wintypes.HANDLE, wintypes.LPWSTR, wintypes.DWORD,
                      ctypes.c_void_p, ctypes.c_void_p, ctypes.POINTER(wintypes.DWORD),
                      wintypes.LPWSTR, wintypes.DWORD]
    query.restype = wintypes.BOOL
    flags = wintypes.DWORD()
    filesystem = ctypes.create_unicode_buffer(261)
    if not query(int(handle), None, 0, None, None, ctypes.byref(flags), filesystem, len(filesystem)):
        raise ctypes.WinError(ctypes.get_last_error())
    return flags.value, filesystem.value


def local_property_access(path, info):
    import ntsecuritycon
    import win32api
    import win32con
    import win32file
    from winerror import ERROR_ACCESS_DENIED, ERROR_WRITE_PROTECT
    from .operations import SafetyError
    from .platform_support import canonical_path, native_path

    if lexical_remote_location(path) or info.st_reparse_tag == stat.IO_REPARSE_TAG_MOUNT_POINT:
        return {}
    sharing = win32con.FILE_SHARE_READ | win32con.FILE_SHARE_WRITE | win32con.FILE_SHARE_DELETE
    open_flags = win32con.FILE_FLAG_BACKUP_SEMANTICS | 0x00300000  # OPEN_REPARSE_POINT | OPEN_NO_RECALL
    special = info.st_file_attributes & (stat.FILE_ATTRIBUTE_REPARSE_POINT | stat.FILE_ATTRIBUTE_OFFLINE)
    try:
        if special:
            parent = canonical_path(path.parent)
            if lexical_remote_location(parent):
                return {}
            volume = win32file.GetVolumePathName(str(parent))
            _, _, _, flags, filesystem = win32api.GetVolumeInformation(volume)
        else:
            handle = win32file.CreateFile(str(native_path(path)), 0, sharing, None,
                                          win32con.OPEN_EXISTING, open_flags, None)
            try:
                flags, filesystem = _file_volume_information(handle)
            finally:
                handle.Close()
    except (OSError, pywintypes.error, SafetyError):
        return {}
    readonly = bool(flags & win32con.FILE_READ_ONLY_VOLUME)
    if filesystem.casefold() in ('fuse-rclone', 'fuse.rclone'):
        # The VFS may enforce read-only per mount even when its volume flag is unset.
        return dict(filesystem=filesystem, readonly=True) if readonly else dict(filesystem=filesystem)
    if filesystem.casefold() not in ('ntfs', 'refs', 'fat', 'fat32', 'exfat', 'cdfs', 'udf'):
        return {}

    result = dict(filesystem=filesystem, readonly=readonly)
    # Cloud placeholders and links need no data access for a properties dialog.
    if special:
        return result

    # Request a handle without reading, creating or writing any bytes.
    for key, access in (('read', ntsecuritycon.FILE_READ_DATA), ('write', ntsecuritycon.FILE_WRITE_DATA)):
        if key == 'write' and readonly:
            result[key] = False
            continue
        try:
            handle = win32file.CreateFile(str(native_path(path)), access, sharing, None,
                                          win32con.OPEN_EXISTING, open_flags, None)
        except pywintypes.error as error:
            if error.winerror in (ERROR_ACCESS_DENIED, ERROR_WRITE_PROTECT):
                result[key] = False
        else:
            handle.Close()
            result[key] = True
    return result


def properties(path):
    import mimetypes
    import shutil
    import win32security
    path = Path(path)
    info = path.lstat()
    directory = stat.S_ISDIR(info.st_mode)
    result = dict(name=path.name, path=str(path), uri=path.absolute().as_uri(), size=info.st_size,
                  directory=directory, type='directory' if directory else 'file',
                  created=info.st_birthtime, modified=info.st_mtime, accessed=info.st_atime,
                  content_type=None if directory else mimetypes.guess_type(path.name)[0])
    if not info.st_ino:
        return result

    extra = local_property_access(path, info)
    virtual_provider = extra.get('filesystem', '').casefold() in ('fuse-rclone', 'fuse.rclone')
    if not virtual_provider:
        try:
            descriptor = win32security.GetFileSecurity(str(path), win32security.OWNER_SECURITY_INFORMATION)
            name, domain, _ = win32security.LookupAccountSid(None, descriptor.GetSecurityDescriptorOwner())
            extra['owner'] = domain + '\\' + name
        except (OSError, pywintypes.error):
            pass
        try:
            disk = shutil.disk_usage(path)
            extra.update(filesystem_size=disk.total, filesystem_free=disk.free)
        except OSError:
            pass
    if info.st_reparse_tag in (stat.IO_REPARSE_TAG_SYMLINK, stat.IO_REPARSE_TAG_MOUNT_POINT):
        try:
            extra['link'] = os.readlink(path)
        except OSError:
            pass
    if identity := folder_identity(path, info):
        extra['folder_identity'] = identity

    # A network path or mount can disappear or refer to a different object
    # while the secondary, path-based queries run.
    try:
        observed = path.lstat()
    except OSError:
        return result
    if os.path.samestat(info, observed) and observed.st_birthtime_ns == info.st_birthtime_ns:
        result.update(extra)
    return result


def storage_bus_type(root):
    import win32file
    from win32con import FILE_SHARE_READ, FILE_SHARE_WRITE, OPEN_EXISTING

    # STORAGE_PROPERTY_QUERY for StorageDeviceProperty, with the structure's padding.
    query = bytes(12)
    try:
        device = win32file.CreateFile('\\\\.\\' + root.drive, 0, FILE_SHARE_READ | FILE_SHARE_WRITE,
                                      None, OPEN_EXISTING, 0, None)
        try:
            header = win32file.DeviceIoControl(device, 0x2D1400, query, 8)
            size = int.from_bytes(header[4:8], 'little')
            if not 36 <= size <= 65536:
                return None
            descriptor = win32file.DeviceIoControl(device, 0x2D1400, query, size)
        finally:
            device.Close()
    except (OSError, pywintypes.error):
        return None
    if len(descriptor) >= 36:
        # BusType follows the four string offsets in STORAGE_DEVICE_DESCRIPTOR.
        return int.from_bytes(descriptor[28:32], 'little')
    return None


def drive_location(root):
    import win32api
    import win32file

    kind = win32file.GetDriveType(str(root))
    if kind in (0, 1):
        return None
    # USB disks with fixed media are typically presented as DRIVE_FIXED.
    usb = kind == 2 or (kind == 3 and storage_bus_type(root) == 7)
    name = str(root)
    serial = None
    # Network enumeration must not wait for disconnected servers.
    if kind in (2, 3, 5):
        try:
            volume = win32api.GetVolumeInformation(str(root))
            label = volume[0]
            serial = volume[1]
            if label:
                name = f'{label} ({root.drive})'
        except (OSError, pywintypes.error) as error:
            if (usb or kind == 5) and getattr(error, 'winerror', None) in _REMOVED_MEDIA_ERRORS:
                return None  # The drive letter can survive the removal of its medium.
    row = dict(id=str(root), path=str(root), name=name, mounted=True,
               eject=kind in (2, 5), unmount=kind == 4,
               kind='USB' if usb else {4: 'Network', 5: 'DVD'}.get(kind, 'Drive'))
    if (usb or kind == 5) and serial is not None:
        row['media_serial'] = serial
    if usb:
        try:
            row['volume_id'] = win32file.GetVolumeNameForVolumeMountPoint(str(root)).casefold()
        except (OSError, pywintypes.error):
            pass  # The filesystem serial can still identify this medium.
    return row



def storage_device_number(root):
    """Return the Windows storage device type and number, shared by its partitions."""
    from struct import unpack
    import win32file
    from win32con import FILE_SHARE_READ, FILE_SHARE_WRITE, OPEN_EXISTING

    device = win32file.CreateFile('\\\\.\\' + root.drive, 0, FILE_SHARE_READ | FILE_SHARE_WRITE,
                                  None, OPEN_EXISTING, 0, None)
    try:
        result = win32file.DeviceIoControl(device, 0x2D1080, None, 12)  # IOCTL_STORAGE_GET_DEVICE_NUMBER
    finally:
        device.Close()
    device_type, device_number, _ = unpack('<III', result)
    return device_type, device_number


def ensure_removable_drive_can_eject(selected, root):
    import win32file

    if selected['kind'] != 'USB':
        return  # A DVD eject only addresses its selected optical unit.
    other_roots = {Path(value) for value in selected.get('reserved_drives', ())}
    other_roots = {path for path in other_roots if path != root and path.anchor == str(path)
                   and len(path.drive) == 2 and win32file.GetDriveType(str(path)) in (2, 3)}
    if not other_roots:
        return
    try:
        device = storage_device_number(root)
        related = any(storage_device_number(path) == device for path in sorted(other_roots))
    except (OSError, pywintypes.error) as error:
        raise OSError('Datenträger eines offenen Auftrags konnte nicht geprüft werden. / '
                      'Could not verify the drive of an unfinished transfer.') from error
    if related:
        raise OSError('Ein offener Auftrag verwendet eine Partition dieses Datenträgers. / '
                      'An unfinished transfer uses a partition on this drive.')


def same_removable_media(previous, current, *, require_identity=False):
    if not current or current.get('kind') != previous['kind']:
        return False
    keys = [key for key in ('volume_id', 'media_serial') if key in previous]
    if require_identity:
        return bool(keys) and all(key in current and previous[key] == current[key] for key in keys)
    return all(key not in current or previous[key] == current[key] for key in keys)


def windows_drive_root(path):
    root = Path(path)
    if len(root.drive) != 2 or not root.drive[0].isalpha() or root.drive[1] != ':' or root.anchor != str(root):
        raise ValueError('A Windows drive root is required')
    return root


def verify_removal_target(selected, root):
    ensure_removable_drive_can_eject(selected, root)
    if not same_removable_media(selected, drive_location(root), require_identity=True):
        raise OSError('Datenträger hat sich geändert. Datenträger erneut auswählen. / Drive changed. Select the drive again.')


def locations():
    import win32wnet

    result = [row for root in drive_roots() if (row := drive_location(root)) is not None]
    mapped = {row['id'].rstrip('\\').casefold(): row for row in result if row['unmount']}
    try:
        enumeration = win32wnet.WNetOpenEnum(1, 1, 0, None)  # RESOURCE_CONNECTED, disk
        try:
            while True:
                resources = win32wnet.WNetEnumResource(enumeration, 0)
                if not resources:
                    break
                for resource in resources:
                    local = (resource.lpLocalName or '').rstrip('\\').casefold()
                    if resource.lpRemoteName and local in mapped:
                        row = mapped[local]
                        row['remote'] = resource.lpRemoteName
                        row['name'] = f"{resource.lpRemoteName} ({row['id'][:2]})"
                    if resource.lpRemoteName and not resource.lpLocalName:
                        name = resource.lpRemoteName
                        result.append(dict(id=name, path=name, name=name, mounted=True,
                                           eject=False, unmount=True, kind='Network'))
        finally:
            enumeration.Close()
    except pywintypes.error:
        pass
    from .windows_devices import locations as portable_locations
    try:
        result.extend(portable_locations())
    except OSError:
        # An unavailable WPD service must not hide ordinary disks and shares.
        # Explicit connection attempts still report their device error.
        pass
    return result


def directory_size(path, expected_identity=None, *, report_identity=False, language=None):
    from .operations import SafetyError
    from .platform_support import native_path
    from .resumable_copy import is_appledouble_companion, is_windows_smb_partial

    root = Path(path)
    smb = is_windows_smb_partial(root)
    replacement_message = {
        'de': 'Der Ordner wurde ausgetauscht. Eigenschaften erneut öffnen.',
        'en': 'The folder was replaced. Reopen its properties.',
    }
    changed = replacement_message.get(language, ' / '.join(replacement_message.values()))
    def read_folder():
        try:
            info = root.lstat()
            directory = stat.S_ISDIR(info.st_mode) and getattr(info, 'st_reparse_tag', 0) not in (
                stat.IO_REPARSE_TAG_MOUNT_POINT, stat.IO_REPARSE_TAG_SYMLINK)
            return directory, folder_identity(root, info) if directory else None
        except (FileNotFoundError, NotADirectoryError):
            return False, None

    directory, original = read_folder()
    if expected_identity is not None and (not directory or original != expected_identity):
        raise RuntimeError(changed)
    if not directory:
        raise ValueError('Not a directory, or a link: ' + str(root))
    result = dict(bytes=0, files=0, directories=0, errors=0, complete=True)

    def finish():
        directory, current = read_folder()
        if not directory or current != original:
            raise RuntimeError(changed)
        if report_identity:
            if original is not None:
                result['folder_identity'] = original
            if original is None or len(original) == 2:
                result['folder_identity_limited'] = True
        return result

    queue = [root]
    deadline = time.monotonic() + 10
    scanned = 0
    while queue:
        try:
            with os.scandir(queue.pop()) as stream:
                for entry in stream:
                    if time.monotonic() > deadline or scanned >= 100000:
                        result['complete'] = False
                        return finish()
                    scanned += 1
                    try:
                        if entry.is_symlink() or entry.is_junction():
                            continue
                        info = entry.stat(follow_symlinks=False)
                    except OSError:
                        result['errors'] += 1
                        continue
                    if stat.S_ISDIR(info.st_mode):
                        result['directories'] += 1
                        queue.append(Path(entry.path))
                    else:
                        if smb and entry.name.startswith('._'):
                            try:
                                if is_appledouble_companion(native_path(Path(entry.path))):
                                    continue
                            except (OSError, SafetyError):
                                # Unconfirmed companions still count as files.
                                pass
                        result['files'] += 1
                        result['bytes'] += info.st_size
        except OSError:
            result['errors'] += 1
    result['complete'] = not result['errors']
    return finish()


def network_path(uri):
    from urllib.parse import urlsplit, unquote
    parsed = urlsplit(uri)
    if parsed.scheme == 'smb':
        host = parsed.hostname
        if ':' in host:
            host = host.replace(':', '-').replace('%', 's') + '.ipv6-literal.net'
        return '\\\\' + host + unquote(parsed.path).replace('/', '\\')
    if parsed.scheme in ('dav', 'davs'):
        host = parsed.hostname + ('@SSL' if parsed.scheme == 'davs' else '')
        if parsed.port:
            host += '@' + str(parsed.port)
        return '\\\\' + host + '\\DavWWWRoot' + unquote(parsed.path).replace('/', '\\')
    raise ValueError('SFTP / FTP / FTPS: bitte über Online-Orte verbinden / Connect using Online locations')


def disconnect_network_location(mapping):
    import win32wnet
    from winerror import ERROR_BUSY, ERROR_DEVICE_IN_USE, ERROR_OPEN_FILES, ERROR_SHARING_VIOLATION

    identifier = mapping['id']
    remote = PureWindowsPath(mapping['remote'])
    path = PureWindowsPath(identifier)
    if len(path.drive) == 2 and path.drive.endswith(':'):
        identifier = path.drive
        if PureWindowsPath(win32wnet.WNetGetConnection(identifier)) != remote:
            raise RuntimeError('Das Netzlaufwerk ist inzwischen anders verbunden. / The mapped drive now points to a different share.')
    elif path != remote or not path.drive.startswith('\\\\'):
        raise ValueError('Invalid network location')
    try:
        win32wnet.WNetCancelConnection2(identifier, 0, False)
    except pywintypes.error as error:
        if error.winerror in (ERROR_BUSY, ERROR_DEVICE_IN_USE, ERROR_OPEN_FILES, ERROR_SHARING_VIOLATION):
            raise RuntimeError('Dateien auf der Freigabe sind noch geöffnet. Schließen und erneut versuchen. / '
                               'Files on the share are still open. Close them and try again.') from None
        raise


def dispatch(action, identifier):
    if action == 'disconnect-network':
        disconnect_network_location(identifier)
        return locations()
    if action == 'ssh-fingerprints':
        from .windows_ssh import scan
        return scan(identifier['host'], identifier['port'])
    if action == 'mount' and identifier.startswith('wpd:'):
        from .windows_devices import mount
        mount(identifier)
        return locations()
    if action == 'unmount' and identifier.startswith('wpd:'):
        from .windows_devices import unmount
        unmount(identifier)
        return locations()
    if action == 'scan':
        from winerror import ERROR_FILE_NOT_FOUND
        from .platform_support import native_path

        result = []
        try:
            entries = os.scandir(identifier)
        except FileNotFoundError as error:
            # WinFsp can return ERROR_FILE_NOT_FOUND for an existing directory
            # with no matches. Never treat an absent or disconnected path as empty.
            if error.winerror == ERROR_FILE_NOT_FOUND and native_path(Path(identifier)).is_dir():
                return []
            raise
        with entries:
            for entry in entries:
                try:
                    info = entry.stat(follow_symlinks=False)
                    result.append(dict(name=entry.name, path=entry.path, directory=entry.is_dir(),
                                       size=info.st_size, modified=info.st_mtime,
                                       link=entry.is_symlink() or entry.is_junction()))
                except FileNotFoundError:
                    continue
                except PermissionError as error:
                    result.append(dict(name=entry.name, path=entry.path, directory=False, error=str(error)))
        return result
    if action == 'properties':
        return properties(identifier)
    if action == 'directory-size':
        if isinstance(identifier, dict):
            return directory_size(identifier['path'], identifier.get('folder_identity'), report_identity=True,
                                  language=identifier.get('language'))
        return directory_size(identifier)
    if action == 'list':
        return locations()
    if action == 'drive-location':
        return drive_location(windows_drive_root(identifier))
    if action == 'open-with':
        import ctypes
        from ctypes import wintypes
        import pythoncom

        class OpenAsInfo(ctypes.Structure):
            _fields_ = [('path', wintypes.LPCWSTR), ('class_name', wintypes.LPCWSTR), ('flags', wintypes.DWORD)]

        path, owner = (identifier['path'], identifier['owner']) if isinstance(identifier, dict) else (identifier, None)
        info = OpenAsInfo(path, None, 4)  # OAIF_EXEC opens the selected file.
        picker = ctypes.windll.shell32.SHOpenWithDialog
        picker.argtypes = [wintypes.HWND, ctypes.POINTER(OpenAsInfo)]
        picker.restype = ctypes.c_long
        pythoncom.CoInitialize()
        try:
            result = picker(owner, ctypes.byref(info))
        finally:
            pythoncom.CoUninitialize()
        if result not in (0, -2147023673):  # HRESULT_FROM_WIN32(ERROR_CANCELLED)
            raise OSError(f'Windows-App-Auswahl fehlgeschlagen / Windows app picker failed (0x{result & 0xffffffff:08x})')
        return {'launched': result == 0}
    if action == 'connect':
        import win32netcon
        import win32wnet
        from winerror import (ERROR_BAD_NETPATH, ERROR_BAD_NET_NAME, ERROR_NO_NET_OR_BAD_PATH,
                              ERROR_SERVICE_DISABLED, ERROR_SERVICE_DOES_NOT_EXIST)

        resource = win32wnet.NETRESOURCE()
        resource.dwType = win32netcon.RESOURCETYPE_DISK
        resource.lpRemoteName = network_path(identifier)
        webdav = identifier.lower().startswith(('dav:', 'davs:'))
        if identifier.lower().startswith('smb:'):
            from pathlib import PureWindowsPath
            path = PureWindowsPath(resource.lpRemoteName)
            if path.drive and len(path.drive.lstrip('\\').split('\\')) >= 2:
                resource.lpRemoteName = path.drive
        flags = win32netcon.CONNECT_INTERACTIVE | (win32netcon.CONNECT_TEMPORARY if webdav else win32netcon.CONNECT_PROMPT)
        try:
            win32wnet.WNetAddConnection3(0, resource, None, None, flags)
        except pywintypes.error as error:
            if webdav and error.winerror in (ERROR_BAD_NETPATH, ERROR_BAD_NET_NAME, ERROR_NO_NET_OR_BAD_PATH,
                                             ERROR_SERVICE_DISABLED, ERROR_SERVICE_DOES_NOT_EXIST):
                raise RuntimeError(
                    'Windows-WebDAV nicht erreichbar. Adresse und den Windows-Dienst WebClient prüfen '
                    'oder über Online-Orte verbinden. / Windows WebDAV unavailable. Check the address '
                    f'and Windows WebClient service, or connect via Online locations. [WinError {error.winerror}]'
                ) from None
            raise
        rows = locations()
        if not any(row.get('remote', row['id']).rstrip('\\').casefold() == resource.lpRemoteName.casefold()
                   for row in rows):
            rows.append(dict(id=resource.lpRemoteName, name=resource.lpRemoteName, path=resource.lpRemoteName,
                             mounted=True, eject=False, unmount=True, kind='Network'))
        return rows
    if action == 'unmount':
        import win32wnet
        win32wnet.WNetCancelConnection2(identifier.rstrip('\\') if len(identifier) <= 3 else identifier, 0, False)
        return locations()
    if action == 'check-safe-removal':
        verify_removal_target(identifier, windows_drive_root(identifier['path']))
        return None
    if action == 'eject':
        import pythoncom
        import win32api
        import win32com.client
        selected = identifier if isinstance(identifier, dict) else None
        if selected is not None:
            identifier = selected['path']
            root = windows_drive_root(identifier)
        # Let the shell perform safe removal; never force-dismount a busy volume.
        pythoncom.CoInitialize()
        try:
            item = win32com.client.Dispatch('Shell.Application').Namespace(17).ParseName(identifier)
            if item is None:
                raise OSError('Drive unavailable')
            if selected is not None:
                verify_removal_target(selected, root)
            item.InvokeVerb('Eject')
            for _ in range(100):
                try:
                    win32api.GetVolumeInformation(identifier)
                except pywintypes.error as error:
                    if error.winerror in _REMOVED_MEDIA_ERRORS:
                        return locations()
                    if error.winerror not in (5, 32):
                        raise
                    # Windows can deny access while safe removal is in progress.
                    # Retry; permission/sharing errors alone are never success.
                time.sleep(.1)
            raise OSError('Laufwerk noch verbunden. Windows „Hardware sicher entfernen“ verwenden. / Drive still connected; use Windows Safely Remove Hardware.')
        finally:
            pythoncom.CoUninitialize()
    raise ValueError('Unsupported Windows integration: ' + action)


def invoke(action='list', identifier='', cancel=None):
    from .platform_support import helper_command
    command = helper_command('windows_bridge')
    request = json.dumps(dict(action=action, id=identifier))
    timeout = 15 if action in ('list', 'scan', 'properties', 'directory-size', 'ssh-fingerprints',
                               'disconnect-network', 'drive-location', 'check-safe-removal') else None
    with ExitStack() as cleanup:
        process = cleanup.enter_context(subprocess.Popen(
            command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            text=True, encoding='utf-8'))
        start, first = time.monotonic(), True
        completed = False
        try:
            while True:
                if cancel is not None and cancel.is_set():
                    raise RuntimeError('Abgebrochen / Cancelled')
                if timeout and time.monotonic() - start > timeout:
                    raise subprocess.TimeoutExpired(command, timeout)
                try:
                    output, errors = process.communicate(request if first else None, timeout=.1)
                    completed = True
                    break
                except subprocess.TimeoutExpired:
                    first = False
            value = json.loads(output)
            if process.returncode or 'error' in value:
                error = RuntimeError(value.get('error', errors))
                if action == 'scan' and isinstance(code := value.get('winerror'), int):
                    error.winerror = code
                raise error
            return value['locations']
        finally:
            if not completed:
                try:
                    if process.poll() is None:
                        process.kill()
                finally:
                    # A descendant can hold an inherited pipe open after the helper
                    # has exited. Closing that pipe may block on Windows.
                    Thread(target=cleanup.pop_all().close, daemon=True).start()


@native_errors
def keyring(state, identifier, action, secret=None):
    import hashlib
    import win32cred
    # A control credential is created before mount and read after mount. Its
    # identity must not depend on Windows resolving the mounted volume.
    namespace = Path(os.path.abspath(state))
    # Resolve only the local parent: this also preserves existing credentials
    # when Windows canonicalizes a short directory name or its casing.
    namespace = namespace.parent.resolve() / namespace.name
    target = 'OpenCommander/' + hashlib.sha256(os.fsencode(namespace)).hexdigest() + '/' + identifier
    if action == 'store':
        win32cred.CredWrite(dict(Type=win32cred.CRED_TYPE_GENERIC, TargetName=target,
                                UserName='OpenCommander', CredentialBlob=secret,
                                Persist=win32cred.CRED_PERSIST_LOCAL_MACHINE), 0)
        return True
    try:
        if action == 'lookup':
            return win32cred.CredRead(target, win32cred.CRED_TYPE_GENERIC)['CredentialBlob'].decode('utf-16-le')
        if action == 'clear':
            win32cred.CredDelete(target, win32cred.CRED_TYPE_GENERIC)
            return True
    except (OSError, pywintypes.error) as error:
        if error.winerror == 1168:
            return None
        raise
    raise ValueError('Unknown credential operation')


@native_errors
def remove_readonly_empty_directory(path):
    import ntsecuritycon
    import win32con
    import win32file
    from ctypes import wintypes

    access = win32con.DELETE | ntsecuritycon.FILE_READ_ATTRIBUTES | ntsecuritycon.FILE_WRITE_ATTRIBUTES
    share = win32con.FILE_SHARE_READ | win32con.FILE_SHARE_WRITE | win32con.FILE_SHARE_DELETE
    flags = win32con.FILE_FLAG_BACKUP_SEMANTICS | 0x00200000  # FILE_FLAG_OPEN_REPARSE_POINT
    handle = win32file.CreateFile(str(path), access, share, None, win32con.OPEN_EXISTING, flags, None)
    try:
        attributes = _file_information(handle).attributes
        required = win32con.FILE_ATTRIBUTE_DIRECTORY | win32con.FILE_ATTRIBUTE_READONLY
        if attributes & required != required or attributes & win32con.FILE_ATTRIBUTE_REPARSE_POINT:
            raise ctypes.WinError(5)
        # The filesystem rejects a nonempty directory, including changes
        # after this handle was opened. No attributes or descendants are changed.
        disposition = wintypes.DWORD(0x11)  # DELETE | IGNORE_READONLY_ATTRIBUTE
        kernel = ctypes.WinDLL('kernel32', use_last_error=True)
        callback = kernel.SetFileInformationByHandle
        callback.argtypes = [wintypes.HANDLE, ctypes.c_int, ctypes.c_void_p, wintypes.DWORD]
        callback.restype = wintypes.BOOL
        if not callback(int(handle), 21, ctypes.byref(disposition), ctypes.sizeof(disposition)):
            raise ctypes.WinError(ctypes.get_last_error())
    finally:
        handle.Close()


@native_errors
def set_times(path, info, *, creation_ns=None):
    import ntsecuritycon
    import win32file
    from ctypes import wintypes
    access = ntsecuritycon.FILE_WRITE_ATTRIBUTES
    handle = win32file.CreateFile(str(path), access, 7, None, 3, 0x02200000, None)
    try:
        def stamp(ns):
            ticks = ns // 100 + 116444736000000000
            return wintypes.FILETIME(ticks & 0xffffffff, ticks >> 32)
        access, modified = stamp(info.st_atime_ns), stamp(info.st_mtime_ns)
        kernel = ctypes.WinDLL('kernel32', use_last_error=True)
        callback = kernel.SetFileTime
        callback.argtypes = [wintypes.HANDLE, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p]
        callback.restype = wintypes.BOOL
        creation = stamp(creation_ns) if creation_ns is not None else None
        if not callback(int(handle), ctypes.byref(creation) if creation is not None else None,
                        ctypes.byref(access), ctypes.byref(modified)):
            raise ctypes.WinError(ctypes.get_last_error())
    finally:
        handle.Close()


@native_errors
def set_copy_attributes(path, source_attributes):
    import ntsecuritycon
    import win32con
    import win32file
    from ctypes import wintypes

    access = ntsecuritycon.FILE_READ_ATTRIBUTES | ntsecuritycon.FILE_WRITE_ATTRIBUTES
    share = win32con.FILE_SHARE_READ | win32con.FILE_SHARE_WRITE | win32con.FILE_SHARE_DELETE
    flags = win32con.FILE_FLAG_BACKUP_SEMANTICS | 0x00200000  # FILE_FLAG_OPEN_REPARSE_POINT
    handle = win32file.CreateFile(str(path), access, share, None, win32con.OPEN_EXISTING, flags, None)
    try:
        attributes = _file_information(handle).attributes
        if attributes & win32con.FILE_ATTRIBUTE_REPARSE_POINT:
            return
        copied = win32con.FILE_ATTRIBUTE_HIDDEN | win32con.FILE_ATTRIBUTE_READONLY
        wanted = (attributes & ~copied) | (source_attributes & copied)
        if wanted == attributes:
            return
        wanted &= ~win32con.FILE_ATTRIBUTE_NORMAL

        class BasicInfo(ctypes.Structure):
            _fields_ = [('creation_time', ctypes.c_longlong), ('access_time', ctypes.c_longlong),
                        ('write_time', ctypes.c_longlong), ('change_time', ctypes.c_longlong),
                        ('attributes', wintypes.DWORD)]

        basic = BasicInfo(attributes=wanted or win32con.FILE_ATTRIBUTE_NORMAL)
        callback = ctypes.WinDLL('kernel32', use_last_error=True).SetFileInformationByHandle
        callback.argtypes = [wintypes.HANDLE, ctypes.c_int, ctypes.c_void_p, wintypes.DWORD]
        callback.restype = wintypes.BOOL
        if not callback(int(handle), 0, ctypes.byref(basic), ctypes.sizeof(basic)):
            raise ctypes.WinError(ctypes.get_last_error())
    finally:
        handle.Close()


def _private_acl():
    import win32api
    import win32con
    import win32security
    import ntsecuritycon
    token = win32security.OpenProcessToken(win32api.GetCurrentProcess(), win32con.TOKEN_QUERY)
    try:
        user = win32security.GetTokenInformation(token, win32security.TokenUser)[0]
    finally:
        token.Close()
    system = win32security.CreateWellKnownSid(win32security.WinLocalSystemSid, None)
    acl = win32security.ACL()
    for sid in (user, system):
        acl.AddAccessAllowedAceEx(win32security.ACL_REVISION_DS,
                                 win32con.OBJECT_INHERIT_ACE | win32con.CONTAINER_INHERIT_ACE,
                                 ntsecuritycon.FILE_ALL_ACCESS, sid)
    return acl


def protect_private_directory(path):
    """Windows chmod does not restrict readers; give private backend data a DACL."""
    import win32security
    win32security.SetNamedSecurityInfo(str(path), win32security.SE_FILE_OBJECT,
        win32security.DACL_SECURITY_INFORMATION | win32security.PROTECTED_DACL_SECURITY_INFORMATION,
                                 None, None, _private_acl(), None)


def _protect_existing_metadata(path, acl):
    import win32con
    import win32file
    import win32security
    flags = win32security.DACL_SECURITY_INFORMATION | win32security.PROTECTED_DACL_SECURITY_INFORMATION

    # MAXIMUM_ALLOWED suppresses propagation to existing descendants. New
    # files inherit the root ACL, including temporary settings and SQLite files.
    try:
        handle = win32file.CreateFile(str(path), win32con.MAXIMUM_ALLOWED, 7, None, 3,
                                      0x02200000, None)  # directory support, open reparse point
    except pywintypes.error as error:
        if error.winerror in (2, 3):
            return False
        raise
    try:
        if _file_information(handle).attributes & stat.FILE_ATTRIBUTE_REPARSE_POINT:
            raise OSError('Profile metadata must be stored on a local path without redirects')
        win32security.SetSecurityInfo(handle, win32security.SE_FILE_OBJECT, flags, None, None, acl, None)
    finally:
        handle.Close()
    return True


@native_errors
def protect_cloud_config(state):
    """Protect an existing rclone config as well as the directory it inherits from."""
    acl = _private_acl()
    directory = state / 'online'
    if _protect_existing_metadata(directory, acl):
        _protect_existing_metadata(directory / 'rclone.conf', acl)


@native_errors
def protect_profile_metadata(state):
    """Secure local app metadata without applying ACLs to existing mount points."""
    acl = _private_acl()
    if not _protect_existing_metadata(state, acl):
        raise FileNotFoundError(state)
    for name in ('settings.ini', 'history.json', 'transfers.sqlite3',
                 'transfers.sqlite3-journal', 'transfers.sqlite3-wal', 'transfers.sqlite3-shm'):
        _protect_existing_metadata(state / name, acl)
    protect_cloud_config(state)


def private_key_readers(path):
    """Only this user, SYSTEM and local administrators may read a private key."""
    import win32api
    import win32con
    import win32security
    import ntsecuritycon
    token = win32security.OpenProcessToken(win32api.GetCurrentProcess(), win32con.TOKEN_QUERY)
    try:
        user = win32security.GetTokenInformation(token, win32security.TokenUser)[0]
        session_readers = {str(sid) for sid, flags in
                           win32security.GetTokenInformation(token, win32security.TokenGroups)
                           if flags & 0xC0000000 == 0xC0000000}  # SE_GROUP_LOGON_ID
    finally:
        token.Close()
    allowed = {str(user), str(win32security.CreateWellKnownSid(win32security.WinLocalSystemSid, None)),
               str(win32security.CreateWellKnownSid(win32security.WinBuiltinAdministratorsSid, None))}
    allowed.update(session_readers)
    acl = win32security.GetNamedSecurityInfo(str(path), win32security.SE_FILE_OBJECT,
                                            win32security.DACL_SECURITY_INFORMATION).GetSecurityDescriptorDacl()
    if acl is None:
        return False
    for index in range(acl.GetAceCount()):
        header, mask, sid = acl.GetAce(index)
        if header[0] == win32security.ACCESS_ALLOWED_ACE_TYPE and mask & ntsecuritycon.FILE_READ_DATA:
            identity = str(sid)
            if identity not in allowed:
                return False
    return True
