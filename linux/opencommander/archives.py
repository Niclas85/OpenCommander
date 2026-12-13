"""Read archive formats through libarchive; extraction writes only regular files."""
from contextlib import contextmanager
from dataclasses import dataclass
from datetime import datetime, timezone
import io
import os
from pathlib import Path, PurePosixPath
import stat
import sys
import shutil
import tempfile
import time
import unicodedata
import zipfile

if getattr(sys, 'frozen', False) and os.name != 'nt':
    os.environ['LIBARCHIVE'] = str(Path(sys._MEIPASS) / 'libarchive.so.13')
import libarchive
from .operations import ARCHIVE_LIMIT, ARCHIVE_MAX_BYTES, ARCHIVE_MAX_ENTRIES, SafetyError, checked_members
from .path_probe import file_stamp, identified_entry_stat, link_stat
from .platform_support import native_path, validate_component

EXTENSIONS = ('.zip', '.7z', '.rar', '.tar', '.tgz', '.tar.gz', '.tbz', '.tbz2',
              '.tar.bz2', '.txz', '.tar.xz', '.tar.zst')
DRAG_MEMBER_LIMIT = 256 * 1024**2
DRAG_EXPORT_LIFETIME = 15 * 60
ARCHIVE_CHANGED = 'Archiv wurde geändert. Ansicht neu laden. / Archive changed. Reload the folder.'
ARCHIVE_MEMBER_MISSING = 'Archiveintrag fehlt. Ansicht neu laden. / Archive member missing. Reload the folder.'
ARCHIVE_EMPTY = 'Dieses Archiv ist leer. / This archive is empty.'
ZIP_SOURCE_CHANGED = 'ZIP-Quelle wurde geändert. Wähle die Dateien erneut. / ZIP source changed. Select the files again.'


def plan_zip(sources, check):
    """Capture the input tree before creating any archive or staging directory."""
    entries, seen = [], set()
    pending = [(source, source.name, None) for source in reversed(sources)]
    total = 0
    while pending:
        check()
        path, name, listed = pending.pop()
        component = path.name
        validate_component(component)
        normalized = unicodedata.normalize('NFC', name).casefold()
        if not component or '\\' in component or ':' in name.split('/', 1)[0] or normalized in seen:
            raise SafetyError(f'Unsicherer oder doppelter ZIP-Name / Unsafe or duplicate ZIP name: {name}')
        if len(entries) >= ARCHIVE_MAX_ENTRIES:
            raise SafetyError(ARCHIVE_LIMIT)
        disk_path = native_path(path)
        info = disk_path.lstat()
        if listed is not None and file_stamp(info) != file_stamp(listed):
            raise SafetyError(ZIP_SOURCE_CHANGED)
        directory = stat.S_ISDIR(info.st_mode)
        if link_stat(info) or not (directory or stat.S_ISREG(info.st_mode)):
            raise SafetyError(f'Nicht unterstützter ZIP-Eintrag / Unsupported ZIP input: {path}')
        entries.append((disk_path, name, info))
        seen.add(normalized)
        if directory:
            children = []
            with os.scandir(disk_path) as stream:
                for child in stream:
                    check()
                    if len(children) + len(pending) + len(entries) >= ARCHIVE_MAX_ENTRIES:
                        raise SafetyError(ARCHIVE_LIMIT)
                    children.append((path / child.name, name + '/' + child.name, identified_entry_stat(child)))
            if file_stamp(disk_path.lstat()) != file_stamp(info):
                raise SafetyError(ZIP_SOURCE_CHANGED)
            pending.extend(sorted(children, key=lambda child: child[1], reverse=True))
        else:
            total += info.st_size
            if total > ARCHIVE_MAX_BYTES:
                raise SafetyError(ARCHIVE_LIMIT)
    return entries, total


def write_zip(archive, entry, check, progress):
    path, name, info = entry
    check()
    date = time.localtime(info.st_mtime)[:6]
    if date[0] < 1980:
        date = (1980, 1, 1, 0, 0, 0)
    elif date[0] > 2107:
        date = (2107, 12, 31, 23, 59, 58)
    directory = stat.S_ISDIR(info.st_mode)
    member = zipfile.ZipInfo(name + '/' if directory else name, date_time=date)
    member.create_system = 3
    member.external_attr = (info.st_mode & 0xffff) << 16
    if directory:
        member.external_attr |= 0x10
        archive.writestr(member, b'')
        return
    member.file_size = info.st_size
    member.compress_type = zipfile.ZIP_DEFLATED
    stamp = file_stamp(info)
    flags = os.O_RDONLY | getattr(os, 'O_NOFOLLOW', 0) | getattr(os, 'O_NONBLOCK', 0) | getattr(os, 'O_BINARY', 0)
    with os.fdopen(os.open(path, flags), 'rb') as source:
        opened = os.fstat(source.fileno())
        if file_stamp(opened) != stamp:
            raise SafetyError(ZIP_SOURCE_CHANGED)
        remaining = info.st_size
        with archive.open(member, 'w', force_zip64=True) as output:
            while remaining:
                check()
                chunk = source.read(min(1024 * 1024, remaining))
                if not chunk:
                    raise SafetyError(ZIP_SOURCE_CHANGED)
                output.write(chunk)
                remaining -= len(chunk)
                progress(len(chunk), name)
        after = os.fstat(source.fileno())
        if (file_stamp(after) != stamp or after.st_ctime_ns != opened.st_ctime_ns
                or file_stamp(path.lstat()) != stamp):
            raise SafetyError(ZIP_SOURCE_CHANGED)


def is_archive(path):
    return str(path).lower().endswith(EXTENSIONS)


def archive_identity(path):
    info = Path(path).stat()
    return info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns


@contextmanager
def archive_snapshot(path, expected=None):
    try:
        stamp = archive_identity(path)
        if expected is not None and stamp != expected:
            raise SafetyError(ARCHIVE_CHANGED)
        with open_archive(path) as archive:
            yield archive, stamp
        if archive_identity(path) != stamp:
            raise SafetyError(ARCHIVE_CHANGED)
    except FileNotFoundError:
        raise SafetyError(ARCHIVE_CHANGED) from None


def archive_format(path):
    name = str(path).lower()
    suffix = next((value for value in EXTENSIONS if name.endswith(value)), Path(name).suffix)
    return {'.tgz': 'TAR.GZ', '.tbz': 'TAR.BZ2', '.tbz2': 'TAR.BZ2', '.txz': 'TAR.XZ'}.get(
        suffix, suffix[1:].upper())


def member_timestamp(member):
    if isinstance(member, zipfile.ZipInfo):
        try:
            # Preserve the ZIP wall-clock fields without assuming a time zone.
            return datetime(*member.date_time, tzinfo=timezone.utc).timestamp()
        except ValueError:
            return None
    return member.modified


def member_path(member):
    return str(PurePosixPath(member.filename)) + ('/' if member.is_dir() else '')


def file_member(entries, name):
    member = next((item for item in entries if not item.is_dir() and member_path(item) == name), None)
    if member is None:
        raise SafetyError(ARCHIVE_MEMBER_MISSING)
    return member


@dataclass(frozen=True)
class DraggedArchive:
    path: Path
    members: tuple[str, ...]
    stamp: tuple
    view: object | None = None


@dataclass
class Member:
    filename: str
    file_size: int
    external_attr: int
    directory: bool
    flag_bits: int = 0
    modified: float | int | None = None
    def is_dir(self):
        return self.directory


class BlockStream(io.RawIOBase):
    def __init__(self, blocks):
        super().__init__()
        self.blocks = iter(blocks)
        self.pending = memoryview(b'')
    def readable(self):
        return True
    def readinto(self, buffer):
        if not self.pending:
            self.pending = memoryview(next(self.blocks, b''))
        count = min(len(buffer), len(self.pending))
        buffer[:count] = self.pending[:count]
        self.pending = self.pending[count:]
        return count


class NativeArchive:
    def __init__(self, path):
        self.path = str(path)
        self.members = None
    def __enter__(self):
        return self
    def __exit__(self, *args):
        return False
    def infolist(self):
        if self.members is None:
            members = []
            total = 0
            with libarchive.file_reader(self.path) as stream:
                for entry in stream:
                    name = entry.pathname
                    if entry.isdir and name in ('.', './'):
                        continue  # Ordinary TAR root marker, never an output path.
                    name = str(PurePosixPath(name)) + ('/' if entry.isdir else '')
                    mode = entry.mode
                    if entry.linkpath or not (entry.isdir or entry.isreg):
                        mode = stat.S_IFLNK
                    size = entry.size or 0
                    if size < 0:
                        raise SafetyError('Invalid archive size')
                    total += size
                    if len(members) >= 100_000 or total > 4 * 1024**3:
                        raise SafetyError('Archive limit: 100,000 entries / 4 GiB unpacked')
                    members.append(Member(name, size, mode << 16, entry.isdir, modified=entry.mtime))
            self.members = members
        return self.members
    def getinfo(self, name):
        return next(member for member in self.infolist() if member.filename == name)
    def blocks(self, selected):
        expected = {str(PurePosixPath(member.filename)): member for member in selected}
        with libarchive.file_reader(self.path) as stream:
            for entry in stream:
                key = str(PurePosixPath(entry.pathname))
                member = expected.get(key)
                if member is None:
                    continue
                if entry.linkpath or not (entry.isdir or entry.isreg) or (entry.size or 0) != member.file_size:
                    raise SafetyError('Archive changed while reading')
                del expected[key]
                yield member, entry.get_blocks()
        if expected:
            raise SafetyError('Archive members no longer exist')
    @contextmanager
    def open(self, member):
        if isinstance(member, str):
            member = self.getinfo(member)
        for info, blocks in self.blocks([member]):
            with io.BufferedReader(BlockStream(blocks)) as stream:
                yield stream
            return
        raise SafetyError('Archive member no longer exists')


def open_archive(path):
    return zipfile.ZipFile(path) if str(path).lower().endswith('.zip') else NativeArchive(path)


def member_blocks(archive, selected):
    if isinstance(archive, NativeArchive):
        yield from archive.blocks(selected)
    else:
        for member in selected:
            if member.is_dir():
                yield member, iter(())
            else:
                with archive.open(member) as stream:
                    yield member, iter(lambda: stream.read(1024 * 1024), b'')


def extraction_layout(entries, members, flatten):
    if members is None:
        return {entry.filename: PurePosixPath(entry.filename) for entry in entries}
    requested = {PurePosixPath(member) for member in members}
    layout, found, output = {}, set(), set()
    roots = {}
    for entry in entries:
        path = PurePosixPath(entry.filename)
        matches = [part for part in (*reversed(path.parents), path) if part in requested]
        if not matches:
            continue
        found.update(matches)
        root = matches[0]
        if flatten and roots.setdefault(root.name.casefold() if os.name == 'nt' else root.name, root) != root:
            raise SafetyError(f'Archive selection contains duplicate name: {root.name}')
        relative = PurePosixPath(root.name) / path.relative_to(root) if flatten else path
        key = str(relative).casefold() if os.name == 'nt' else str(relative)
        if key in output:
            raise SafetyError(f'Archive selection contains duplicate output: {relative}')
        output.add(key)
        layout[entry.filename] = relative
    if found != requested:
        raise SafetyError('Einträge im Archiv fehlen. Ansicht neu laden. / Archive entries are missing. Reload the folder.')
    return layout


def extract_payload(path, payload, members, *, check, report, flatten=False, expected=None, sync=False):
    """Write a validated archive selection to an empty private directory."""
    check()
    with archive_snapshot(path, expected) as (archive, _):
        entries = checked_members(archive)
        layout = extraction_layout(entries, members, flatten)
        selected = [entry for entry in entries if entry.filename in layout]
        if not selected:
            raise SafetyError(ARCHIVE_EMPTY)
        if flatten:
            sizes = {}
            for entry in selected:
                root = layout[entry.filename].parts[0]
                sizes[root] = sizes.get(root, 0) + entry.file_size
                if sizes[root] > DRAG_MEMBER_LIMIT:
                    raise SafetyError('Beim Ziehen sind höchstens 256 MiB je Archiveintrag möglich. / '
                                      'Archive drag limit: 256 MiB per item.')
        for entry, blocks in member_blocks(archive, selected):
            check()
            target = payload.joinpath(*layout[entry.filename].parts)
            if entry.is_dir():
                target.mkdir(parents=True, exist_ok=True)
                continue
            target.parent.mkdir(parents=True, exist_ok=True)
            with target.open('xb') as stream:
                total = 0
                for block in blocks:
                    check()
                    total += len(block)
                    if total > entry.file_size:
                        raise SafetyError('Archive size mismatch')
                    stream.write(block)
                    report(len(block), entry.filename)
                if sync:
                    stream.flush()
                    os.fsync(stream.fileno())
                if total != entry.file_size:
                    raise SafetyError('Archive size mismatch')
    check()


def new_export_directory(cache):
    cache = Path(cache)
    cache.mkdir(mode=0o700, exist_ok=True)
    if cache.is_symlink():
        raise SafetyError('Drag export cache must be a local directory')
    cutoff = time.time() - DRAG_EXPORT_LIFETIME
    for directory in cache.glob('export-*'):
        try:
            info = directory.lstat()
        except FileNotFoundError:
            continue
        if stat.S_ISDIR(info.st_mode) and info.st_mtime < cutoff:
            shutil.rmtree(directory, ignore_errors=True)
    return Path(tempfile.mkdtemp(prefix='export-', dir=cache))


def prepare_drag_export(cache, selection, check, *, report=lambda *_: None):
    """Materialize copies for native file-URL consumers in an app-owned cache."""
    output = new_export_directory(cache)
    try:
        extract_payload(selection.path, output, selection.members, check=check,
                        report=report, flatten=True, expected=selection.stamp)
        return output, tuple(sorted(output.iterdir()))
    except Exception:
        shutil.rmtree(output, ignore_errors=True)
        raise
