import os
from contextlib import contextmanager
from pathlib import Path
import shutil
import subprocess
from tempfile import TemporaryDirectory
import pytest
from PySide6.QtCore import QSize
from PySide6.QtGui import QImage, QColor
from opencommander.media import read_image, thumbnail, media_kind


def test_thumbnail_dimensions_and_corrupt_file(tmp_path):
    path = tmp_path / 'wide.PNG'
    image = QImage(1200, 600, QImage.Format_RGB32)
    image.fill(QColor('green'))
    image.save(str(path))
    result = thumbnail(path, 'image')
    assert result.width() == 96 and result.height() == 48
    assert media_kind(path) == 'image'
    assert media_kind('MOVIE.MP4') == 'video'
    assert media_kind('music.flac') == 'audio'
    path.write_bytes(b'bad image')
    with pytest.raises(ValueError):
        read_image(path, QSize(96, 64))


def test_small_preview_does_not_expand_decoded_image(tmp_path):
    path = tmp_path / 'small.jpg'
    image = QImage(160, 90, QImage.Format_RGB32)
    image.fill(QColor('blue'))
    assert image.save(str(path))
    assert read_image(path, QSize(2560, 1600)).size() == QSize(160, 90)


@pytest.mark.skipif(not shutil.which('ffmpeg'), reason='ffmpeg is optional for video thumbnails')
def test_video_thumbnail(tmp_path):
    path = tmp_path / 'sample.mp4'
    subprocess.run(['ffmpeg', '-v', 'error', '-f', 'lavfi', '-i', 'color=c=blue:s=160x90:d=0.2',
                    '-c:v', 'mpeg4', str(path)], check=True, timeout=10)
    result = thumbnail(path, 'video')
    assert not result.isNull()
    assert result.width() <= 96 and result.height() <= 64


def test_online_jpeg_downloads_sequentially_and_decodes(tmp_path):
    import threading
    from opencommander.media import online_image
    from opencommander.filesystem import Entry
    path = tmp_path / 'photo.JPG'
    image = QImage(640, 320, QImage.Format_RGB32)
    image.fill(QColor('blue'))
    assert image.save(str(path))
    entry = Entry(path.name, path, False, path.stat().st_size)
    progress = []
    result = online_image(entry, QSize(96, 64), threading.Event(), lambda count, total: progress.append((count, total)))
    assert result.size() == QSize(96, 48)
    assert progress[-1] == (entry.size, entry.size)


def test_online_download_reports_progress_before_helper_exit(tmp_path, monkeypatch):
    import sys
    from threading import Event
    from opencommander import media, platform_support
    from opencommander.filesystem import Entry

    helper = tmp_path / 'helper.py'
    helper.write_text('''
import json
from pathlib import Path
import sys
import time

request = json.load(sys.stdin)
target = Path(request['target'])
print(json.dumps({'bytes': 1}), flush=True)
acknowledged = target.with_suffix('.ack')
deadline = time.monotonic() + 3
while not acknowledged.exists():
    if time.monotonic() > deadline:
        sys.exit(1)
    time.sleep(0.01)
target.write_bytes(b'data')
print(json.dumps({'done': True, 'bytes': 4}), flush=True)
''', encoding='utf-8')
    monkeypatch.setattr(platform_support, 'helper_command', lambda _: [sys.executable, str(helper)])
    target = tmp_path / 'preview.mp4'
    entry = Entry('source.mp4', tmp_path / 'source.mp4', False, 4)
    progress = []

    def reported(count, total):
        progress.append((count, total))
        target.with_suffix('.ack').touch()

    assert media.download_online(entry, target, Event(), reported) == target
    assert progress == [(1, 4), (4, 4)]
    assert target.read_bytes() == b'data'


@contextmanager
def blocked_image_stream(tmp_path):
    if os.name != 'nt':
        import time
        source = tmp_path / 'blocked.jpg'
        os.mkfifo(source)
        yield source, lambda: time.sleep(.15)
        return

    from uuid import uuid4
    import pywintypes
    import win32event
    import win32file
    import win32pipe

    source = Path(r'\\.\pipe') / f'OpenCommander-media-test-{uuid4().hex}.jpg'
    pipe = win32pipe.CreateNamedPipe(str(source), win32pipe.PIPE_ACCESS_OUTBOUND | win32file.FILE_FLAG_OVERLAPPED,
                                    win32pipe.PIPE_REJECT_REMOTE_CLIENTS, 1, 4096, 4096, 0, None)
    try:
        event = win32event.CreateEvent(None, True, False, None)
        try:
            connection = pywintypes.OVERLAPPED()
            connection.hEvent = event
            win32pipe.ConnectNamedPipe(pipe, connection)

            def wait_for_reader():
                assert win32event.WaitForSingleObject(event, 8000) == win32event.WAIT_OBJECT_0
                win32file.GetOverlappedResult(pipe, connection, False)

            yield source, wait_for_reader
        finally:
            win32file.CancelIo(pipe)
            event.Close()
    finally:
        pipe.Close()


def test_online_text_prefix_is_bounded_and_does_not_stage_a_copy(tmp_path):
    from opencommander.media import read_online_prefix

    path = tmp_path / 'Grüße 日本語.data'
    payload = 'Grüße 日本語 👋'.encode('utf-8')
    path.write_bytes(payload)
    assert read_online_prefix(path, 13) == payload[:13]
    assert sorted(tmp_path.iterdir()) == [path]
    assert path.read_bytes() == payload


@pytest.mark.skipif(os.name != 'nt', reason='Windows SMB file verification')
@pytest.mark.parametrize('change', ['replaced', 'grew', 'during-decode'])
def test_smb_thumbnail_rejects_replacement_and_changes_around_decode(tmp_path, monkeypatch, change):
    from threading import Event
    from opencommander import media
    from opencommander.filesystem import Entry
    from opencommander.windows_native import open_regular, smb_thumbnail_stamp

    def make_image(path, color):
        picture = QImage(32, 32, QImage.Format_RGB32)
        picture.fill(QColor(color))
        assert picture.save(str(path))

    source, replacement = tmp_path / 'Red.bmp', tmp_path / 'Blue.bmp'
    make_image(source, 'red')
    make_image(replacement, 'blue')
    fd = open_regular(source, os.O_RDONLY, uncached=True)
    try:
        snapshot = smb_thumbnail_stamp(fd)
    finally:
        os.close(fd)
    entry = Entry(source.name, source, False, source.stat().st_size,
                  thumbnail_share=r'\\server\share', thumbnail_snapshot=snapshot)
    monkeypatch.setattr(media, 'ONLINE_THUMBNAIL_LIMIT', 1024**2)
    decoder = media.read_image
    staged = []

    def decode(path, size):
        staged.append(path)
        image = decoder(path, size)
        assert image.pixelColor(0, 0).name() == '#ff0000'
        listed = source.stat()
        source.write_bytes(replacement.read_bytes())
        os.utime(source, ns=(listed.st_atime_ns, listed.st_mtime_ns))
        return image

    if change == 'replaced':
        replacement.replace(source)
    elif change == 'grew':
        with source.open('ab') as stream:
            stream.truncate(1024**2 + 1)
    monkeypatch.setattr(media, 'read_image', decode)
    if change == 'grew':
        with pytest.raises(ValueError, match='Online media too large'):
            media.online_image(entry, QSize(96, 64), Event())
    else:
        with pytest.raises(media.OnlineSourceChanged):
            media.online_image(entry, QSize(96, 64), Event())
    assert len(staged) == int(change == 'during-decode')
    assert all(not path.parent.exists() for path in staged)


def test_online_text_prefix_times_out_during_a_blocked_read(tmp_path, monkeypatch):
    import threading
    from opencommander import media

    monkeypatch.setattr(media, 'ONLINE_TEXT_TIMEOUT', 1)
    errors = []

    def read(source):
        try:
            media.read_online_prefix(source, 32)
        except Exception as error:
            errors.append(error)

    with blocked_image_stream(tmp_path) as (source, wait_for_reader):
        if os.name == 'nt':
            source = Path(str(source).replace('\\\\.\\', '\\\\?\\', 1))
        thread = threading.Thread(target=read, args=(source,), daemon=True)
        thread.start()
        wait_for_reader()
        thread.join(5)
        assert not thread.is_alive()
        assert len(errors) == 1 and isinstance(errors[0], TimeoutError)



@pytest.mark.skipif(os.name != 'nt', reason='Windows SMB helper teardown')
def test_online_text_prefix_reports_timeout_before_helper_teardown(tmp_path, monkeypatch):
    import subprocess
    from threading import Event, Thread
    from opencommander import media

    cleanup_started, release, cleanup_done, delivered = (Event() for _ in range(4))

    class BlockedWindowsHelper:
        def __init__(self, command, **kwargs):
            self.command = command

        def __enter__(self):
            return self

        def __exit__(self, *args):
            cleanup_started.set()
            release.wait(5)
            cleanup_done.set()

        def communicate(self, request, timeout):
            raise subprocess.TimeoutExpired(self.command, timeout)

        def poll(self):
            return None

        def kill(self):
            pass

    monkeypatch.setattr(media.subprocess, 'Popen', BlockedWindowsHelper)

    def read():
        try:
            media.read_online_prefix(tmp_path / 'blocked.txt', 32)
        except TimeoutError:
            delivered.set()

    task = Thread(target=read, daemon=True)
    task.start()
    try:
        assert cleanup_started.wait(2)
        assert delivered.wait(2)
        assert not cleanup_done.is_set()
    finally:
        release.set()
        task.join(3)
    assert cleanup_done.wait(2)


def test_online_image_cancel_interrupts_blocked_read(tmp_path):
    import threading
    from opencommander.media import online_image
    from opencommander.filesystem import Entry
    cancel = threading.Event()
    errors = []
    def read(source):
        try:
            online_image(Entry(source.name, source, False), QSize(96, 64), cancel)
        except Exception as error:
            errors.append(error)
    with blocked_image_stream(tmp_path) as (source, wait_for_reader):
        thread = threading.Thread(target=read, args=(source,), daemon=True)
        thread.start()
        try:
            wait_for_reader()
            assert thread.is_alive() and not errors
        finally:
            cancel.set()
            thread.join(2)
    assert not thread.is_alive()
    assert len(errors) == 1 and isinstance(errors[0], RuntimeError)
    assert 'Cancelled' in str(errors[0])


def test_online_thumbnail_rejects_oversized_file_before_download(tmp_path):
    import threading
    from opencommander.media import online_image
    from opencommander.filesystem import Entry
    entry = Entry('large.jpg', tmp_path / 'absent.jpg', False, 33 * 1024**2)
    with pytest.raises(ValueError, match='too large'):
        online_image(entry, QSize(96, 64), threading.Event())


def test_online_media_cache_preserves_bytes_permissions_and_actual_limit(tmp_path):
    import threading
    from opencommander.media import download_online
    from opencommander.filesystem import Entry
    source = tmp_path / 'movie.mp4'
    source.write_bytes(b'video payload' * 200000)
    entry = Entry(source.name, source, False, source.stat().st_size)
    with TemporaryDirectory(dir=tmp_path, prefix='preview-') as cache:
        target = Path(cache) / 'preview.mp4'
        progress = []
        assert download_online(entry, target, threading.Event(), lambda *args: progress.append(args)) == target
        assert target.read_bytes() == source.read_bytes()
        if os.name == 'nt':
            import win32api
            import win32con
            import win32security

            token = win32security.OpenProcessToken(win32api.GetCurrentProcess(), win32con.TOKEN_QUERY)
            try:
                user = win32security.GetTokenInformation(token, win32security.TokenUser)[0]
            finally:
                token.Close()
            system = win32security.CreateWellKnownSid(win32security.WinLocalSystemSid, None)
            administrators = win32security.CreateWellKnownSid(win32security.WinBuiltinAdministratorsSid, None)
            owner_rights = win32security.CreateWellKnownSid(win32security.WinCreatorOwnerRightsSid, None)
            descriptor = win32security.GetNamedSecurityInfo(
                str(target), win32security.SE_FILE_OBJECT,
                win32security.DACL_SECURITY_INFORMATION | win32security.OWNER_SECURITY_INFORMATION)
            acl = descriptor.GetSecurityDescriptorDacl()
            trustees = {str(acl.GetAce(index)[2]) for index in range(acl.GetAceCount())}
            assert str(descriptor.GetSecurityDescriptorOwner()) == str(user)
            assert trustees & {str(user), str(owner_rights)}
            assert trustees <= {str(user), str(owner_rights), str(system), str(administrators)}
        else:
            assert target.stat().st_mode & 0o777 == 0o600
        assert progress[-1] == (entry.size, entry.size)
        # A provider's advertised size must not bypass the actual byte bound.
        entry.size = 0
        partial = target.with_name('too-large.mp4')
        with pytest.raises(ValueError, match=r'Online media too large \(limit 1 MiB\)'):
            download_online(entry, partial, threading.Event(), limit=1024**2)
        if os.name == 'nt':
            assert not partial.exists()
        else:
            assert partial.stat().st_size == 1024**2
        assert source.read_bytes() == target.read_bytes()
