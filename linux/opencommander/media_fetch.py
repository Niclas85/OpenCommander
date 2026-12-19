"""Read-only helper isolating slow FUSE reads from the Qt process."""
import json
import os
import sys
from hashlib import sha256


class DownloadLimitExceeded(ValueError):
    pass


class DownloadSourceChanged(ValueError):
    pass


def smb_open(source):
    if not __package__:
        sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    from opencommander.operations import SafetyError
    from opencommander.platform_support import native_path
    from opencommander.windows_native import open_regular

    try:
        return open_regular(native_path(source), os.O_RDONLY, uncached=True)
    except (FileNotFoundError, SafetyError):
        raise DownloadSourceChanged from None


def fetch_smb_thumbnail(request, report):
    fd = smb_open(request['source'])
    from opencommander.windows_native import smb_thumbnail_stamp, uncached_blocks

    try:
        initial = smb_thumbnail_stamp(fd)
        limit = request['limit']
        if initial[2] > limit:
            raise DownloadLimitExceeded
        listed = request['thumbnail']
        # Write/change timestamps may settle at first open. Start the read with
        # the opened file's version as long as identity and length still match.
        if initial[2] != listed['size'] or (listed['snapshot'] and list(initial[:3]) != listed['snapshot'][:3]):
            raise DownloadSourceChanged
        transferred = 0
        digest = sha256()
        with open(request['target'], 'xb') as out:
            os.chmod(request['target'], 0o600)
            for block in uncached_blocks(fd):
                transferred += len(block)
                if transferred > limit:
                    raise DownloadLimitExceeded
                out.write(block)
                digest.update(block)
                report(transferred)
        if transferred != initial[2] or smb_thumbnail_stamp(fd) != initial:
            raise DownloadSourceChanged
        return transferred, {'stamp': initial, 'sha256': digest.hexdigest()}
    finally:
        os.close(fd)


def verify_smb_thumbnail(source, snapshot):
    fd = smb_open(source)
    from opencommander.windows_native import smb_thumbnail_stamp, uncached_blocks

    try:
        stamp = snapshot['stamp']
        if list(smb_thumbnail_stamp(fd)) != stamp:
            raise DownloadSourceChanged
        digest = sha256()
        count = 0
        # Some SMB servers retain metadata across an in-place replacement.
        # Prove that the bounded object still matches the pixels just decoded.
        for block in uncached_blocks(fd):
            count += len(block)
            if count > stamp[2]:
                raise DownloadSourceChanged
            digest.update(block)
        if count != stamp[2] or digest.hexdigest() != snapshot['sha256'] or list(smb_thumbnail_stamp(fd)) != stamp:
            raise DownloadSourceChanged
    finally:
        os.close(fd)


def fetch(source, target, limit, report):
    transferred = 0
    with open(source, 'rb') as inp:
        # Check the opened file before staging when a Windows listing is stale.
        if os.name == 'nt' and os.fstat(inp.fileno()).st_size > limit:
            raise DownloadLimitExceeded
        with open(target, 'xb') as out:
            os.chmod(target, 0o600)
            while True:
                block = inp.read(min(1024 * 1024, limit - transferred + 1))
                if not block:
                    break
                transferred += len(block)
                if transferred > limit:
                    raise DownloadLimitExceeded
                out.write(block)
                report(transferred)
    return transferred


if __name__ == '__main__':
    request = json.load(sys.stdin)
    if request.get('prefix'):
        try:
            with open(request['source'], 'rb') as source:
                sys.stdout.buffer.write(source.read(request['limit']))
        except OSError:
            sys.exit(1)
        sys.exit(0)

    def report(count):
        print(json.dumps({'bytes': count}), flush=True)
    try:
        if 'verify-thumbnail' in request:
            verify_smb_thumbnail(request['source'], request['verify-thumbnail'])
            result = {'done': True}
        elif 'thumbnail' in request:
            count, snapshot = fetch_smb_thumbnail(request, report)
            result = {'done': True, 'bytes': count, 'snapshot': snapshot}
        else:
            count = fetch(request['source'], request['target'], request['limit'], report)
            result = {'done': True, 'bytes': count}
        print(json.dumps(result), flush=True)
    except DownloadLimitExceeded:
        print(json.dumps({'reason': 'too-large'}), flush=True)
        sys.exit(1)
    except DownloadSourceChanged:
        print(json.dumps({'reason': 'source-changed'}), flush=True)
        sys.exit(1)
    except Exception:
        # Never echo provider errors which could contain credentials.
        print(json.dumps({'error': 'Online-Medium konnte nicht geladen werden. Verbindung, Leserechte und Dateigröße prüfen. / Could not download online media.'}), flush=True)
        sys.exit(1)
