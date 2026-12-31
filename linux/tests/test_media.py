import os
import sys
from pathlib import Path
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


def test_online_thumbnail_discards_result_when_source_changes_during_decode(tmp_path, monkeypatch):
    from threading import Event
    from opencommander import media
    from opencommander.filesystem import Entry
    from opencommander.media_fetch import MediaVersionChanged
    from opencommander.path_probe import preview_file_stamp

    source = tmp_path / 'photo.png'
    source.write_bytes(b'old image')
    stamp = tuple(preview_file_stamp(source))
    entry = Entry(source.name, source, False, len(b'old image'), file_stamp=stamp)
    copy_paths = []

    def read_then_edit(copy, size):
        assert copy != source and copy.read_bytes() == b'old image'
        copy_paths.append(copy)
        source.write_bytes(b'new image')
        os.utime(source, ns=(stamp[4], stamp[4] + 5_000_000_000))
        return QImage(16, 16, QImage.Format_RGB32)

    monkeypatch.setattr(media, 'read_image', read_then_edit)
    with pytest.raises(MediaVersionChanged):
        media.online_image(entry, QSize(96, 64), Event())
    assert source.read_bytes() == b'new image'
    assert len(copy_paths) == 1 and not copy_paths[0].exists()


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


@pytest.mark.parametrize('fs_type, submount, expected', [
    ('fuse.gvfsd-fuse', 'ftp:host=127.0.0.1', True),
    ('fuse.gvfsd-fuse', 'ftps:host=127.0.0.1', True),
    ('fuse.gvfsd-fuse', 'smb-share:server=127.0.0.1', False),
    ('fuse.rclone', 'ftp:host=127.0.0.1', False),
])
def test_ftp_thumbnail_reload_identifies_external_gvfs_mount(tmp_path, monkeypatch, fs_type, submount, expected):
    from types import SimpleNamespace

    from opencommander import filesystem

    if sys.platform == 'win32':
        pytest.skip('Linux-only GVFS mount detection')
    directory = tmp_path / submount / 'images'
    monkeypatch.setattr(filesystem, '_linux_remote_location', lambda _:
                        (directory, SimpleNamespace(filesystem=fs_type, root=tmp_path)))
    assert filesystem.gvfs_ftp_location(directory) is expected


def test_thumbnail_reload_invalidates_only_the_requested_directory(tmp_path, monkeypatch):
    from collections import OrderedDict
    from opencommander.media import ThumbnailCache

    directory = tmp_path / 'remote'
    sibling = tmp_path / 'local' / 'keep.png'
    requested = directory / 'changed.png'
    nested = directory / 'subfolder' / 'keep.png'
    cache = ThumbnailCache.__new__(ThumbnailCache)
    cache.cache = OrderedDict((key, object()) for key in ((requested,), (sibling,), (nested,)))
    cache.failures = dict.fromkeys(cache.cache, 1)
    cancelled = []

    def cancel_matching(matches):
        cancelled.extend(key for key in cache.cache if matches(key, None))

    monkeypatch.setattr(cache, 'cancel_matching', cancel_matching)
    cache.reload_directory(directory)
    assert cancelled == [(requested,)]
    assert list(cache.cache) == [(sibling,), (nested,)]
    assert list(cache.failures) == [(sibling,), (nested,)]


@pytest.mark.parametrize('kind,change', [
    ('ftp', None), ('ftp', 'configuration'), ('ftp', 'mount'), ('ftp', 'size'), ('ftp', 'remote-version'),
    ('ftps', None), ('ftps', 'trust'), ('sftp', None), ('sftp', 'trust'),
    ('sftp-key', None), ('sftp-key', 'remote-version'), ('sftp-key', 'key-file'),
])
def test_server_image_checks_bound_mount_and_exact_read_size(tmp_path, monkeypatch, kind, change):
    from hashlib import sha256
    import stat
    from threading import Event
    from types import SimpleNamespace

    from opencommander import cloud_listing, cloud_read, desktop, provider_mounts, rclone_runtime, server_connections
    from opencommander.media_fetch import MediaVersionChanged

    identifier = 'oc_ftptest'
    key_login = kind == 'sftp-key'
    if key_login and sys.platform != 'linux':
        pytest.skip('Linux-only SFTP mount credentials')
    profile = dict(id=identifier, kind='sftp' if key_login else kind, remote_directory='/Test images/')
    if kind == 'ftps':
        ca = tmp_path/'public-ca.pem'
        ca.write_bytes(b'fixture public CA')
        profile.update(tls_ca_path=str(ca), tls_ca_sha256=sha256(ca.read_bytes()).hexdigest())
        monkeypatch.setattr(server_connections, 'ftps_flags', lambda *_: (
            *server_connections.FTPS_TLS_FLAGS, '--ca-cert', str(ca)))
    main = SimpleNamespace(state_dir=tmp_path / 'profile', online_profiles=[profile])
    root = cloud_read.root_for(main, profile)
    config = cloud_read.config_for(main, profile)
    section = dict(type='sftp' if profile['kind'] == 'sftp' else 'ftp', host='localhost')
    host_keys = ()
    key_digest = None
    if profile['kind'] == 'sftp':
        profile.update(auth_mode='key' if key_login else 'password', server_login=True)
        if key_login:
            fixture_key = tmp_path/'fixture-ssh-key'
            fixture_key.write_bytes(b'synthetic fixture credential')
            fixture_key.chmod(0o600)
            section['key_file'] = str(fixture_key)
            key_digest = sha256(fixture_key.read_bytes()).hexdigest()
        public_keys = tmp_path/'trusted_hosts'
        public_keys.write_text('localhost ssh-ed25519 fixture-public-host-key\n')
        section['known_hosts_file'] = str(public_keys)
        host_keys = tuple(public_keys.read_text().splitlines())
        monkeypatch.setattr(server_connections, 'sftp_host_keys', lambda _: tuple(public_keys.read_text().splitlines()))
    config.write_text(f'[{identifier}]\n'+''.join(f'{name}={value}\n' for name, value in section.items()))
    identity = (root, 'first')
    monkeypatch.setattr(provider_mounts, 'rclone_mount', lambda _: identity)
    cloud_read.remember_server_image_mount(main, profile, root, section, {}, host_keys, key_digest)
    monkeypatch.setattr(rclone_runtime, 'binary', lambda: 'rclone-fixture')
    credentials = {'RCLONE_FTP_HOST': 'override'}
    if not key_login:
        credentials['RCLONE_CONFIG_OC_FTPTEST_PASS'] = 'synthetic-value'
    monkeypatch.setattr(server_connections, 'credential_environment', lambda *_: credentials)
    data = b'image bytes'
    stamp = [1, 2, stat.S_IFREG, len(data), 4, 5]
    monkeypatch.setattr(desktop, 'preview_source_stamp', lambda *args, **kwargs: stamp)
    entry = SimpleNamespace(path=root/'Folder'/'Image.png', name='Image.png', link=False, directory=False,
                            size=len(data), file_stamp=tuple(stamp))
    called = []
    observations = []
    remote = 'oc_ftptest:/Test images/Folder/Image.png'

    def ftp_metadata(args, cancel, deadline, *, environment, single_item):
        assert args[-5:] == ['lsjson', '--stat', '--no-mimetype', '--', remote]
        assert single_item and environment['RCLONE_CONFIG_OC_FTPTEST_HOST'] == 'localhost'
        if change == 'remote-version' and observations:
            observations.append('changed')
        else:
            observations.append('original')
        return {'Name': entry.name, 'IsDir': False, 'Size': entry.size, 'ModTime': observations[-1]}

    monkeypatch.setattr(cloud_listing, 'query', ftp_metadata)

    def read(args, target, size, cancel, report, *, deadline, idle_timeout, env):
        called.append(size)
        assert args[-5:] == ['cat', '--count', str(len(data)+1), '--', remote]
        assert args[1:3] == ['--config', os.devnull]
        if kind == 'ftps':
            assert set(server_connections.FTPS_TLS_FLAGS).issubset(args)
            ca_copy = target.with_name('server-ca.pem')
            assert args[args.index('--ca-cert')+1] == str(ca_copy)
            assert ca_copy.read_bytes() == ca.read_bytes()
        else:
            assert '--ca-cert' not in args
        if profile['kind'] == 'sftp':
            keys_copy = target.with_name('known_hosts')
            assert env['RCLONE_CONFIG_OC_FTPTEST_KNOWN_HOSTS_FILE'] == str(keys_copy)
            assert keys_copy.read_text() == public_keys.read_text()
        assert env['RCLONE_CONFIG_OC_FTPTEST_HOST'] == 'localhost'
        if key_login:
            key_snapshot = Path(env['RCLONE_CONFIG_OC_FTPTEST_KEY_FILE'])
            assert key_snapshot != fixture_key
            assert sha256(key_snapshot.read_bytes()).hexdigest() == key_digest
            assert key_snapshot.stat().st_mode & 0o777 == 0o600
            assert 'RCLONE_CONFIG_OC_FTPTEST_PASS' not in env
        else:
            assert env['RCLONE_CONFIG_OC_FTPTEST_PASS'] == 'synthetic-value'
        assert 'RCLONE_FTP_HOST' not in env
        target.write_bytes(data)

    monkeypatch.setattr(cloud_read, 'read_bounded', read)
    if change == 'configuration':
        config.write_text(f'[{identifier}]\ntype=ftp\nhost=new.example\n')
    elif change == 'mount':
        identity = (root, 'replacement')
    elif change == 'size':
        stamp[3] += 1
    elif change == 'key-file':
        fixture_key.write_bytes(b'different synthetic fixture credential')
    elif change == 'trust':
        if kind == 'sftp':
            public_keys.write_text('localhost ssh-ed25519 replacement-public-host-key\n')
        else:
            ca.write_bytes(b'new fixture public CA')

    def thumbnail():
        assert cloud_read.server_image_profile(main, entry) is profile
        return cloud_read.server_image(main, profile, entry, tmp_path/'thumbnail-cache',
                                        Event(), lambda *_: None, limit=len(data), timeout=10,
                                        idle_timeout=2, decode=lambda target: target.read_bytes())

    if change:
        with pytest.raises(MediaVersionChanged):
            thumbnail()
        if change == 'remote-version':
            assert observations == ['original', 'changed'] and called == [len(data)]
        else:
            assert not called and not observations
    else:
        assert thumbnail() == data
        assert called == [len(data)] and observations == ['original', 'original']


def test_large_local_video_only_gets_thumbnail():
    from types import SimpleNamespace
    from pathlib import Path
    from opencommander.filesystem import Entry
    from opencommander.media import ThumbnailCache, THUMBNAIL_LIMIT

    local = SimpleNamespace(remote=False)
    remote = SimpleNamespace(remote=True)
    path = Path('/test/video.mp4')
    movie = Entry(path.name, path, False, THUMBNAIL_LIMIT+1)
    assert ThumbnailCache.eligible(movie, local) == 'video'
    assert ThumbnailCache.eligible(movie, remote) is None
    movie.cloud_stamp = ('test',)
    assert ThumbnailCache.eligible(movie, local) is None
    assert ThumbnailCache.eligible(Entry('large.jpg', path.with_suffix('.jpg'), False, movie.size), local) is None


def test_timeline_click_and_drag_seek_absolutely():
    from PySide6.QtCore import QPoint, Qt
    from PySide6.QtTest import QTest
    from PySide6.QtWidgets import QApplication
    from opencommander.media import Timeline

    app = QApplication.instance() or QApplication([])
    slider = Timeline(Qt.Horizontal)
    slider.setRange(0, 100_000)
    slider.resize(400, 24)
    slider.show()
    app.processEvents()
    sampled = []
    slider.actionTriggered.connect(lambda _: sampled.append(slider.sliderPosition()))
    QTest.mousePress(slider, Qt.LeftButton, pos=QPoint(300, 12))
    QTest.mouseMove(slider, QPoint(100, 12))
    QTest.mouseRelease(slider, Qt.LeftButton, pos=QPoint(100, 12))
    assert 70_000 < sampled[0] < 80_000
    assert 20_000 < slider.value() < 30_000
    slider.close()
