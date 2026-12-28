"""Overlap local inventory with bounded, anonymous target-volume writes."""
import os
import stat
import threading
from concurrent.futures import ThreadPoolExecutor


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
        # For small selections the extra descriptor, sync and prefix check
        # cost more than the rest of the inventory.
        self.seen += 1
        if self.seen < 16 and info.st_size < 1024 * 1024:
            return
        if len(self.pending) >= 16 or not self.remaining or not info.st_size or self.stop.is_set():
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
            # No directory entry until the ordinary journal owns the target.
            fd = os.open(self.directory, os.O_TMPFILE | os.O_RDWR, 0o600)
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
            return output, stamp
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
        output, stamp = result
        with output:
            if identity(os.fstat(inp.fileno())) != stamp or self.cancel.is_set():
                return False
            try:
                # dir_fd selects linkat with AT_SYMLINK_FOLLOW for the anonymous fd.
                parent = os.open(target.parent, os.O_DIRECTORY | os.O_RDONLY)
                try:
                    os.link(f'/proc/self/fd/{output.fileno()}', target.name, dst_dir_fd=parent,
                            follow_symlinks=True)
                finally:
                    os.close(parent)
            except FileExistsError:
                raise
            except OSError:
                return False
            return True

    def close(self):
        self.stop.set()
        self.worker.shutdown(wait=True, cancel_futures=True)
        for future in self.pending.values():
            if not future.cancelled() and (result := future.result()):
                result[0].close()
        self.pending.clear()
