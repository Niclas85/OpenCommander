"""Read-only helper for checking a typed path off the UI thread."""

import json
import os
import stat
import sys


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
    print(json.dumps(inspect(request['path'], request.get('archive'))))
