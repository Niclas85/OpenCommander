"""Read-only helper for checking typed paths and measuring folders."""

import json
import os
import re
import stat
import sys
import time


FOLDER_CHANGED = 'Ordner wurde ausgetauscht oder ist nicht mehr erreichbar. / Folder changed or is unavailable.'
RECOVERY_DIRECTORY = re.compile(r'\.OpenCommander(?:Trash|Transfer|Move|Undo)-[a-z0-9_]{8}|'
                                r'\.OpenCommander(?:-Recovery|Rename)-[0-9a-f]{32}')


def link_stat(info):
    return stat.S_ISLNK(info.st_mode) or bool(getattr(info, 'st_reparse_tag', 0) & 0x20000000)


def folder_identity(info):
    if stat.S_ISDIR(info.st_mode) and not link_stat(info):
        return [info.st_dev, info.st_ino, getattr(info, 'st_birthtime', None)]
    return None


def current_folder(path):
    try:
        return folder_identity(os.lstat(path))
    except OSError:
        return None


class FolderReport:
    def __init__(self):
        self.bytes = self.entries = self.files = self.directories = self.errors = 0
        self.limit = ''

    def within(self, deadline, maximum):
        if self.limit:
            return False
        if time.monotonic() >= deadline:
            self.limit = 'time'
        elif self.entries >= maximum:
            self.limit = 'entries'
        return not self.limit

    def add_file(self, size):
        self.files += 1
        if type(size) is not int or size < 0:
            self.errors += 1
        elif self.bytes + size > (1 << 63) - 1:
            self.limit = 'overflow'
        else:
            self.bytes += size

    def result(self):
        return dict(vars(self), complete=not self.errors and not self.limit)


def measure_folder(path, expected, *, timeout=9, maximum=100_000):
    if not expected or current_folder(path) != expected:
        return None
    report = FolderReport()
    deadline = time.monotonic() + timeout
    pending = [(path, expected)]
    while pending and report.within(deadline, maximum):
        directory, selected = pending.pop()
        fd = None
        try:
            if os.scandir in os.supports_fd:
                fd = os.open(directory, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
                opened = folder_identity(os.fstat(fd))
            else:
                opened = current_folder(directory)
            if opened != selected:
                report.errors += 1
                continue
            with os.scandir(fd if fd is not None else directory) as children:
                for entry in children:
                    if not report.within(deadline, maximum):
                        break
                    report.entries += 1
                    try:
                        info = entry.stat(follow_symlinks=False)
                    except OSError:
                        report.errors += 1
                        continue
                    if link_stat(info):
                        continue
                    if child := folder_identity(info):
                        if not RECOVERY_DIRECTORY.fullmatch(entry.name):
                            report.directories += 1
                            pending.append((os.path.join(directory, entry.name), child))
                    elif stat.S_ISREG(info.st_mode):
                        report.add_file(info.st_size)
        except OSError:
            report.errors += 1
        finally:
            if fd is not None:
                os.close(fd)
    if current_folder(path) != expected:
        return None
    if not report.limit and time.monotonic() >= deadline:
        report.limit = 'time'
    return report.result()


def inspect(path, archive=None):
    requested = path
    try:
        try:
            mode = os.stat(path).st_mode
        except (FileNotFoundError, NotADirectoryError):
            if archive is None or path == archive:
                raise
            path = archive
            mode = os.stat(path).st_mode
        if stat.S_ISDIR(mode):
            if path != requested:
                return 'missing'
            with os.scandir(path) as entries:
                next(entries, None)
            return 'directory'
        if path == archive and stat.S_ISREG(mode):
            fd = os.open(path, os.O_RDONLY | getattr(os, 'O_NONBLOCK', 0) | getattr(os, 'O_BINARY', 0))
            try:
                return 'archive' if stat.S_ISREG(os.fstat(fd).st_mode) else 'not_folder'
            finally:
                os.close(fd)
        return 'not_folder'
    except (FileNotFoundError, NotADirectoryError):
        return 'missing'
    except PermissionError:
        return 'denied'
    except OSError:
        return 'unavailable'


if __name__ == '__main__':
    request = json.load(sys.stdin)
    path = request['path']
    action = request.get('action')
    if action == 'folder-identity':
        result = current_folder(path)
    elif action == 'folder-size':
        result = measure_folder(path, request.get('identity'))
    else:
        result = inspect(path, request.get('archive'))
    print(json.dumps(result))
