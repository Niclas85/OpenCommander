"""Overlap local inventory with bounded, private target-volume writes."""
import errno
import os
from pathlib import Path
import stat
import tempfile
import threading
from concurrent.futures import ThreadPoolExecutor

from .transfer_store import mount_identity, same_volume


STAGE_PREFIX = '.OpenCommanderTransfer-inventory-'
PREFIX_NAME = 'prefix-'


def identity(info):
    return info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns


class EarlyCopy:
    def __init__(self, directory, cancel, source_device):
        self.source_device = source_device
        self.directory = directory
        self.cancel = cancel
        self.stop = threading.Event()
        self.worker = ThreadPoolExecutor(max_workers=1, thread_name_prefix='inventory-copy')
        self.pending = {}
        self.seen = 0
        self.staged_bytes = 0
        self.remaining = 16 * 1024 * 1024

    def offer(self, source, info):
        # Start with the first nonempty file even in a flat folder of small files.
        # Defer further small files until the inventory warrants staging them.
        if not info.st_size:
            return
        self.seen += 1
        if 1 < self.seen < 16 and info.st_size < 1024 * 1024:
            return
        if len(self.pending) >= 16 or not self.remaining or self.stop.is_set():
            return
        # Keep the first pause boundary identical to write_rest. A larger
        # anonymous prefix would defer cancellation until the entire prefix
        # has been adopted, and can consume the budget for all other files.
        count = min(info.st_size, self.remaining, 1024 * 1024)
        self.remaining -= count
        self.pending[source] = self.worker.submit(self._stage, source, identity(info), count)

    def _stage(self, source, stamp, count):
        if self.stop.is_set() or self.cancel.is_set():
            return
        try:
            fd, name = self.open_prefix()
        except OSError:
            self.stop.set()
            return
        output = os.fdopen(fd, 'w+b')
        keep = False
        try:
            with os.fdopen(os.open(source, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), 'rb') as inp:
                current = os.fstat(inp.fileno())
                if not stat.S_ISREG(current.st_mode) or identity(current) != stamp:
                    return
                while count:
                    if self.cancel.is_set() or self.stop.is_set():
                        return
                    chunk = inp.read(min(count, 1024 * 1024))
                    if not chunk:
                        return
                    output.write(chunk)
                    count -= len(chunk)
                output.flush()
                os.fsync(fd)
                if identity(os.fstat(inp.fileno())) != stamp:
                    return
            self.staged_bytes += output.tell()
            keep = True
            return output, stamp, name
        except OSError:
            # The normal copy will handle unsupported filesystems and errors.
            return
        finally:
            if not keep:
                try:
                    output.close()
                except OSError:
                    pass  # Failed temporary writes were never linked.

    def adopt(self, source, inp, target):
        future = self.pending.pop(source, None)
        result = future.result() if future is not None else None
        if not result:
            return False
        output, stamp, name = result
        with output:
            if identity(os.fstat(inp.fileno())) != stamp or self.cancel.is_set():
                return False
            try:
                parent = os.open(target.parent, os.O_DIRECTORY | os.O_RDONLY)
                try:
                    self.link_prefix(output, name, parent, target.name)
                finally:
                    os.close(parent)
            except FileExistsError:
                raise
            except OSError:
                return False
            return True

    def open_prefix(self):
        # No directory entry until the ordinary journal owns the target.
        return os.open(self.directory, os.O_TMPFILE | os.O_RDWR, 0o600), None

    def link_prefix(self, output, name, parent, target):
        # dir_fd selects linkat with AT_SYMLINK_FOLLOW for the anonymous fd.
        os.link(f'/proc/self/fd/{output.fileno()}', target, dst_dir_fd=parent, follow_symlinks=True)

    def close(self):
        self.stop.set()
        self.worker.shutdown(wait=True, cancel_futures=True)
        for future in self.pending.values():
            if not future.cancelled() and (result := future.result()):
                result[0].close()
        self.pending.clear()


def private_directory(path, expected_inode=None):
    descriptor = os.open(path, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    info = os.fstat(descriptor)
    if (info.st_uid != os.getuid() or info.st_mode & 0o077
            or (expected_inode is not None and info.st_ino != expected_inode)):
        os.close(descriptor)
        raise PermissionError(f'Privater Kopierordner geändert / Private copy directory changed: {path}')
    return descriptor


class NamedEarlyCopy(EarlyCopy):
    """NTFS without O_TMPFILE. The journal owns the prefix directory before any write."""

    def __init__(self, directory, cancel, source_device, descriptor):
        super().__init__(directory, cancel, source_device)
        self.descriptor = descriptor

    def open_prefix(self):
        name = PREFIX_NAME + os.urandom(16).hex()
        flags = os.O_RDWR | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW
        return os.open(name, flags, 0o600, dir_fd=self.descriptor), name

    def link_prefix(self, output, name, parent, target):
        from .operations import SafetyError, rename_new

        current = os.stat(name, dir_fd=self.descriptor, follow_symlinks=False)
        if identity(current) != identity(os.fstat(output.fileno())):
            raise OSError('Private copy prefix changed')
        try:
            rename_new(Path(f'/proc/self/fd/{self.descriptor}') / name,
                       Path(f'/proc/self/fd/{parent}') / target, allow_provider_fallback=False)
            return
        except OSError as error:
            if error.errno not in (errno.EINVAL, errno.ENOSYS, errno.EOPNOTSUPP):
                raise
        # NTFS-3G can link a regular file exclusively even when it cannot
        # perform an exclusive rename. Both names remain inside staging.
        os.link(name, target, src_dir_fd=self.descriptor, dst_dir_fd=parent, follow_symlinks=False)
        try:
            os.unlink(name, dir_fd=self.descriptor)
        except OSError as error:
            raise SafetyError('Kopierzwischenstand konnte nicht übernommen werden / '
                              'Could not adopt the staged copy prefix') from error

    def close(self):
        try:
            super().close()
        finally:
            os.close(self.descriptor)


def prepare_named(store, job, directory, mount, cancel, source_device):
    try:
        stage = Path(tempfile.mkdtemp(prefix=STAGE_PREFIX, dir=directory))
    except OSError:
        return None
    try:
        descriptor = private_directory(stage)
    except OSError:
        stage.rmdir()
        return None
    job['inventory_stage'] = dict(name=stage.name, inode=os.fstat(descriptor).st_ino, mount=mount)
    try:
        store.save(job)
    except Exception:
        os.close(descriptor)
        stage.rmdir()
        job.pop('inventory_stage')
        raise
    return NamedEarlyCopy(directory, cancel, source_device, descriptor)


def discard_named(store, job):
    receipt = job.get('inventory_stage')
    if receipt is None:
        return
    directory = Path(job['directory'])
    name = receipt['name']
    if Path(name).name != name or not name.startswith(STAGE_PREFIX):
        raise OSError('Invalid private inventory staging name')
    if not same_volume(receipt['mount'], mount_identity(directory)):
        raise OSError('Kopierlaufwerk erneut verbinden / Reconnect the copy destination')
    stage = directory / name
    try:
        descriptor = private_directory(stage, receipt['inode'])
    except FileNotFoundError:
        pass
    else:
        try:
            names = os.listdir(descriptor)
            for child in names:
                info = os.stat(child, dir_fd=descriptor, follow_symlinks=False)
                if not (child.startswith(PREFIX_NAME) and stat.S_ISREG(info.st_mode)
                        and info.st_uid == os.getuid()):
                    raise OSError(f'Unexpected contents in private inventory staging: {stage}')
            for child in names:
                os.unlink(child, dir_fd=descriptor)
            if stage.lstat().st_ino != os.fstat(descriptor).st_ino:
                raise OSError(f'Private inventory staging changed: {stage}')
            stage.rmdir()
        finally:
            os.close(descriptor)
    job.pop('inventory_stage')
    store.save(job)
