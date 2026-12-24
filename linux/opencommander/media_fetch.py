"""Helper isolating slow FUSE reads from the Qt process."""
import hashlib
import json
import os
import stat
import sys
import time

if __package__:
    from .path_probe import file_stamp, preview_file_stamp
else:
    from path_probe import file_stamp, preview_file_stamp


class MediaVersionChanged(RuntimeError):
    pass


def fetch(source, target, limit, report, *, expected=None):
    if expected is not None and (not stat.S_ISREG(expected[2]) or preview_file_stamp(source) != list(expected)):
        raise MediaVersionChanged()
    transferred = 0
    with open(source, 'rb') as inp:
        if expected is not None and file_stamp(os.fstat(inp.fileno())) != expected:
            raise MediaVersionChanged()
        with open(target, 'xb') as out:
            os.chmod(target, 0o600)
            while True:
                block = inp.read(min(1024 * 1024, limit - transferred + 1))
                if not block:
                    break
                transferred += len(block)
                if transferred > limit:
                    raise ValueError('Online media exceeds preview download limit')
                out.write(block)
                report(transferred)
        if expected is not None and (file_stamp(os.fstat(inp.fileno())) != expected or
                                     preview_file_stamp(source) != expected):
            raise MediaVersionChanged()
    return transferred


def checksum(source, *, check=lambda: None, report=lambda _: None):
    flags = os.O_RDONLY | getattr(os, 'O_NOFOLLOW', 0) | getattr(os, 'O_NONBLOCK', 0) | getattr(os, 'O_BINARY', 0)
    value = hashlib.sha256()
    transferred = 0
    last_report = time.monotonic()
    check()
    with os.fdopen(os.open(source, flags), 'rb') as stream:
        if not stat.S_ISREG(os.fstat(stream.fileno()).st_mode):
            raise OSError('Not a regular file')
        while True:
            check()
            block = stream.read(1024 * 1024)
            if not block:
                return value.digest()
            value.update(block)
            transferred += len(block)
            now = time.monotonic()
            if now - last_report >= 1:
                report(transferred)
                last_report = now


if __name__ == '__main__':
    request = json.load(sys.stdin)
    def report(count):
        print(json.dumps({'bytes': count}), flush=True)
    try:
        if request.get('action') == 'sha256':
            def heartbeat(_):
                os.utime(request['heartbeat'], None)
            print(json.dumps({'sha256': checksum(request['source'], report=heartbeat).hex()}), flush=True)
        else:
            count = fetch(request['source'], request['target'], request['limit'], report, expected=request.get('expected'))
            print(json.dumps({'done': True, 'bytes': count}), flush=True)
    except MediaVersionChanged:
        print(json.dumps({'changed': True}), flush=True)
        sys.exit(1)
    except Exception:
        # Never echo provider errors which could contain credentials.
        print(json.dumps({'error': 'Online-Medium konnte nicht geladen werden. Verbindung, Leserechte und Dateigröße prüfen. / Could not download online media.'}), flush=True)
        sys.exit(1)
