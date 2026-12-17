import os
import shutil
import subprocess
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


def test_large_image_reports_decoder_limit_when_format_cannot_downscale(tmp_path):
    image = QImage(4097, 4096, QImage.Format_RGB32)
    image.fill(QColor('green'))
    png, jpeg = tmp_path / 'large.png', tmp_path / 'large.jpg'
    assert image.save(str(png))
    assert image.save(str(jpeg))
    with pytest.raises(ValueError, match='64 MiB decoder limit'):
        read_image(png, QSize(96, 64))
    assert read_image(jpeg, QSize(96, 64)).size() == QSize(64, 64)


@pytest.mark.skipif(not hasattr(os, 'mkfifo'), reason='requires a POSIX named pipe')
def test_image_decoder_rejects_a_named_pipe(tmp_path):
    pipe = tmp_path / 'not-an-image.png'
    os.mkfifo(pipe)
    with pytest.raises(ValueError, match='requires a regular file'):
        read_image(pipe, QSize(96, 64))


@pytest.mark.skipif(not shutil.which('ffmpeg'), reason='ffmpeg is optional for video thumbnails')
def test_video_thumbnail(tmp_path):
    path = tmp_path / 'sample.mp4'
    subprocess.run(['ffmpeg', '-v', 'error', '-f', 'lavfi', '-i', 'color=c=blue:s=160x90:d=0.2',
                    '-c:v', 'mpeg4', str(path)], check=True, timeout=10)
    result = thumbnail(path, 'video')
    assert not result.isNull()
    assert result.width() <= 96 and result.height() <= 64


def test_offscreen_video_thumbnail_can_stop_its_decoder(tmp_path, monkeypatch):
    import sys
    import threading
    import time
    from opencommander import media
    original = subprocess.Popen
    started = tmp_path / 'started'
    code = 'import pathlib,sys,time; pathlib.Path(sys.argv[1]).touch(); time.sleep(8)'
    def process(command, **kwargs):
        if command[0] == 'fixture-ffmpeg':
            return original([sys.executable, '-c', code, str(started)], **kwargs)
        return original(command, **kwargs)
    monkeypatch.setattr(media.shutil, 'which', lambda *args: 'fixture-ffmpeg')
    monkeypatch.setattr(media.subprocess, 'Popen', process)
    cancel = threading.Event()
    images = []
    worker = threading.Thread(target=lambda: images.append(thumbnail(tmp_path / 'movie.mp4', 'video', cancel)), daemon=True)
    worker.start()
    try:
        deadline = time.monotonic() + 3
        while not started.exists() and time.monotonic() < deadline:
            time.sleep(.01)
        assert started.exists()
    finally:
        cancel.set()
        worker.join(2)
    assert not worker.is_alive() and images and images[0].isNull()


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


def test_online_image_cancel_interrupts_blocked_read(tmp_path):
    import os
    import threading
    import time
    from opencommander.media import online_image
    from opencommander.filesystem import Entry
    fifo = tmp_path / 'blocked.jpg'
    os.mkfifo(fifo)
    cancel = threading.Event()
    errors = []
    def read():
        try:
            online_image(Entry(fifo.name, fifo, False), QSize(96, 64), cancel)
        except Exception as error:
            errors.append(error)
    thread = threading.Thread(target=read, daemon=True)
    thread.start()
    time.sleep(0.15)
    cancel.set()
    thread.join(2)
    assert not thread.is_alive()
    assert isinstance(errors[0], RuntimeError)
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
    target = tmp_path / 'preview.mp4'
    progress = []
    assert download_online(entry, target, threading.Event(), lambda *args: progress.append(args)) == target
    assert target.read_bytes() == source.read_bytes()
    assert target.stat().st_mode & 0o777 == 0o600
    assert progress[-1] == (entry.size, entry.size)
    # A provider's advertised size must not bypass the actual byte bound.
    entry.size = 0
    with pytest.raises(RuntimeError, match='Could not download'):
        download_online(entry, tmp_path / 'too-large.mp4', threading.Event(), limit=1024)


@pytest.mark.parametrize('when', ['before_read', 'during_read'])
def test_media_fetch_rejects_changed_listed_file(tmp_path, when):
    from opencommander.media_fetch import MediaVersionChanged, fetch
    from opencommander.path_probe import preview_file_stamp

    source, target = tmp_path / 'image.png', tmp_path / 'preview.png'
    source.write_bytes(b'first synthetic file revision')
    listed = preview_file_stamp(source)
    new_bytes = b'second synthetic revision with a different size'
    if when == 'before_read':
        source.write_bytes(new_bytes)

    def report(_):
        if when == 'during_read':
            source.write_bytes(new_bytes)

    with pytest.raises(MediaVersionChanged):
        fetch(source, target, 1024, report, expected=listed)
    assert source.read_bytes() == new_bytes


@pytest.mark.parametrize('finishes', [True, False], ids=['progress', 'stalled'])
def test_online_media_progress_reads_bytes_before_the_helper_receipt(tmp_path, monkeypatch, finishes):
    import sys
    import threading
    from opencommander import platform_support
    from opencommander.filesystem import Entry
    from opencommander.media import download_online

    helper = tmp_path / 'slow_download.py'
    helper.write_text('''import json, pathlib, sys, time
request = json.load(sys.stdin)
target = pathlib.Path(request['target'])
target.write_bytes(b'first ')
while not target.with_suffix('.ready').exists():
    time.sleep(.01)
with target.open('ab') as output:
    output.write(b'second')
print(json.dumps({'done': True, 'bytes': 12}))
''', encoding='utf-8')
    monkeypatch.setattr(platform_support, 'helper_command', lambda name: [sys.executable, str(helper)])
    target = tmp_path / 'download.wav'
    observed = []
    entry = Entry('sample.wav', tmp_path / 'remote.wav', False, 12)
    def progress(count, total):
        observed.append((count, total))
        if finishes and count == 6:
            target.with_suffix('.ready').touch()
    if finishes:
        assert download_online(entry, target, threading.Event(), progress, idle_timeout=2) == target
        assert observed == [(6, 12), (12, 12)] and target.read_bytes() == b'first second'
    else:
        with pytest.raises(TimeoutError, match='timed out'):
            download_online(entry, target, threading.Event(), progress, idle_timeout=.5)
        assert observed == [(6, 12)] and target.read_bytes() == b'first '


def test_pcloud_thumbnail_revision_changes_with_unchanged_listing_metadata(tmp_path, monkeypatch):
    from threading import Event
    from types import SimpleNamespace

    from opencommander import cloud_trash, external_cloud, pcloud_batch_rename
    from opencommander.filesystem import Entry
    from opencommander.media import ThumbnailCache

    modified = 'Tue, 01 Apr 2025 09:30:04 +0000'
    entries = [
        Entry(name, tmp_path / name, False, 4662, 1743499804,
              cloud_stamp=('account', identifier, False, 4662, '2025-04-01T09:30:04Z', {}, ''))
        for identifier, name in [('f17', 'one.jpg'), ('f18', 'two.jpg')]
    ]
    profile = {'kind': 'pcloud'}
    scope = {'kind': 'pcloud', 'config': 'private.conf', 'remote': 'photos:test-folder'}
    rows = [
        dict(id=entry.cloud_stamp[1], name=entry.name, isfolder=False, parentfolderid=20,
             size=entry.size, modified=modified, hash=index + 40)
        for index, entry in enumerate(entries)
    ]
    monkeypatch.setattr(external_cloud, 'root_for', lambda *_: tmp_path)
    monkeypatch.setattr(cloud_trash, 'remote_scope', lambda *_: scope.copy())
    def session(scoped, check):
        assert scoped == dict(scope, folder='')
        check()
        return SimpleNamespace(parent=20, listing=lambda folder: (None, rows))

    monkeypatch.setattr(pcloud_batch_rename, 'Session', session)
    cancel = Event()
    pane = SimpleNamespace(number=1, generation=1)
    initial = pcloud_batch_rename.thumbnail_revisions(None, profile, tmp_path, entries, cancel)
    keys = [ThumbnailCache.key(entry, pane) for entry in initial]
    rows[0]['hash'] += 3
    pane.generation += 1
    updated = pcloud_batch_rename.thumbnail_revisions(None, profile, tmp_path, entries, cancel)
    assert [entry.cloud_stamp for entry in updated] == [entry.cloud_stamp for entry in entries]
    assert ThumbnailCache.key(updated[0], pane) != keys[0]
    assert ThumbnailCache.key(updated[1], pane) == keys[1]
    rows[0]['size'] += 1
    unverified, _ = pcloud_batch_rename.thumbnail_revisions(None, profile, tmp_path, entries, cancel)
    fallback_key = ThumbnailCache.key(unverified, pane)
    pane.generation += 1
    assert fallback_key[3][0] == 'listing'
    assert ThumbnailCache.key(unverified, pane) != fallback_key
