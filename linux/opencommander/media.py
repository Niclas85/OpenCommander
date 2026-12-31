"""Bounded asynchronous thumbnails and an in-app image/audio/video browser."""
from collections import OrderedDict
from contextlib import ExitStack
from functools import lru_cache
from pathlib import Path
from queue import Empty, SimpleQueue
import os
import shutil
import subprocess
import json
import tempfile
import threading
import time

from PySide6.QtCore import Qt, QSize, QUrl, QThreadPool, QTimer
from PySide6.QtGui import QImageReader, QImage, QPixmap, QIcon, QShortcut, QKeySequence
from PySide6.QtWidgets import (QDialog, QVBoxLayout, QHBoxLayout, QLabel, QPushButton,
                              QStackedWidget, QSlider, QProgressBar)
from PySide6.QtMultimedia import QMediaPlayer, QAudioOutput
from PySide6.QtMultimediaWidgets import QVideoWidget
from .desktop import host_environment
from .formatting import human_duration

ONLINE_THUMBNAIL_LIMIT = 32 * 1024**2
ONLINE_IDLE_TIMEOUT = 30
ONLINE_TEXT_TIMEOUT = 15
ONLINE_TIMEOUT_MESSAGE = 'Online-Medium: Zeitüberschreitung / Online media timed out'


class OnlineSourceChanged(ValueError):
    pass


IMAGES = {'.jpg', '.jpeg', '.png', '.gif', '.webp', '.bmp', '.tif', '.tiff', '.svg', '.heic', '.avif'}
VIDEOS = {'.mp4', '.mov', '.mkv', '.webm', '.avi', '.m4v', '.mpeg', '.mpg'}
AUDIO = {'.mp3', '.wav', '.ogg', '.flac', '.m4a', '.aac', '.opus', '.wma'}


@lru_cache(maxsize=1)
def supported_image_suffixes():
    return {bytes(value).decode().lower() for value in QImageReader.supportedImageFormats()}


def media_kind(path):
    suffix = Path(path).suffix.lower()
    if suffix in IMAGES or suffix.lstrip('.') in supported_image_suffixes():
        return 'image'
    return 'video' if suffix in VIDEOS else 'audio' if suffix in AUDIO else None


def read_image(path, size):
    reader = QImageReader(str(path))
    reader.setAllocationLimit(64)
    reader.setAutoTransform(True)
    original = reader.size()
    if original.isValid() and (original.width() > size.width() or original.height() > size.height()):
        reader.setScaledSize(original.scaled(size, Qt.KeepAspectRatio))
    image = reader.read()
    if image.isNull():
        raise ValueError(reader.errorString())
    if image.width() > size.width() or image.height() > size.height():
        return image.scaled(size, Qt.KeepAspectRatio, Qt.SmoothTransformation)
    return image


def read_online_prefix(path, limit):
    """Read only the requested bytes and bound a blocked network filesystem call."""
    from .platform_support import helper_command, native_path

    request = json.dumps(dict(source=str(native_path(path)), limit=limit, prefix=True)).encode('utf-8')
    command = helper_command('media_fetch')
    if os.name == 'nt':
        with ExitStack() as cleanup:
            process = cleanup.enter_context(subprocess.Popen(
                command, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL, env=host_environment()))
            try:
                content, _ = process.communicate(request, timeout=ONLINE_TEXT_TIMEOUT)
            except subprocess.TimeoutExpired:
                pending_cleanup = cleanup.pop_all()

                def reap():
                    with pending_cleanup:
                        if process.poll() is None:
                            process.kill()

                # Windows may hold the pipe open while the redirector unwinds the SMB read.
                threading.Thread(target=reap, daemon=True).start()
                raise TimeoutError from None
            if process.returncode:
                raise OSError
            return content
    try:
        result = subprocess.run(command, input=request, stdout=subprocess.PIPE,
                                stderr=subprocess.DEVNULL, timeout=ONLINE_TEXT_TIMEOUT, check=True,
                                env=host_environment())
    except subprocess.TimeoutExpired:
        raise TimeoutError from None
    except subprocess.CalledProcessError:
        raise OSError from None
    return result.stdout


def download_online(entry, target, cancel, report=lambda *_: None, *, limit=2 * 1024**3, timeout=900,
                    smb_thumbnail=False, limit_exceeded=None):
    """Isolate remote reads in a cancellable process; preserve the file suffix for playback."""
    limit_message = f'Online-Medium zu groß / Online media too large (limit {limit // 1024**2} MiB)'
    if entry.size > limit:
        raise ValueError(limit_message)
    if cancel.is_set():
        raise RuntimeError('Abgebrochen / Cancelled')
    request = dict(source=str(entry.path), target=str(target), limit=limit)
    if smb_thumbnail:
        request['thumbnail'] = dict(size=entry.size, snapshot=entry.thumbnail_snapshot)
    from .platform_support import helper_command
    command = helper_command('media_fetch')
    with subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                          env=host_environment()) as process:
        deadline = time.monotonic() + timeout
        activity = time.monotonic()
        count = -1
        messages = SimpleQueue()

        def read_progress():
            try:
                for line in process.stdout:
                    messages.put(line)
            finally:
                messages.put(None)

        # communicate(timeout=...) only returns partial pipe data on POSIX.
        reader = threading.Thread(target=read_progress, daemon=True)
        reader.start()
        try:
            process.stdin.write(json.dumps(request).encode())
            process.stdin.close()
            result = {}
            while True:
                if cancel.is_set():
                    raise RuntimeError('Abgebrochen / Cancelled')
                now = time.monotonic()
                if now > deadline or now - activity > ONLINE_IDLE_TIMEOUT:
                    raise TimeoutError(ONLINE_TIMEOUT_MESSAGE)
                try:
                    line = messages.get(timeout=0.1)
                except Empty:
                    continue
                if line is None:
                    break
                result = json.loads(line)
                if result.get('reason') == 'too-large':
                    if limit_exceeded is not None:
                        limit_exceeded(limit_message)
                    raise ValueError(limit_message)
                if result.get('reason') == 'source-changed':
                    raise OnlineSourceChanged
                current = result.get('bytes')
                if current is not None and current > count:
                    activity = now
                    count = current
                    report(count, entry.size)
            if process.wait(timeout=2) or not result.get('done'):
                raise RuntimeError(result.get('error', 'Online media download failed'))
            if cancel.is_set():
                raise RuntimeError('Abgebrochen / Cancelled')
            return result['snapshot'] if smb_thumbnail else target
        finally:
            if process.poll() is None:
                process.kill()
            reader.join()


def verify_smb_thumbnail(path, snapshot):
    from .platform_support import helper_command

    request = json.dumps({'source': str(path), 'verify-thumbnail': snapshot}).encode()
    try:
        result = subprocess.run(helper_command('media_fetch'), input=request, capture_output=True,
                                env=host_environment(), timeout=ONLINE_TEXT_TIMEOUT)
    except subprocess.TimeoutExpired:
        raise TimeoutError(ONLINE_TIMEOUT_MESSAGE) from None
    response = json.loads(result.stdout) if result.stdout else {}
    if response.get('reason') == 'source-changed':
        raise OnlineSourceChanged
    if result.returncode or not response.get('done'):
        raise OSError('SMB-Miniatur konnte nicht geprüft werden / Could not verify SMB thumbnail')


def online_image(entry, size, cancel, report=lambda *_: None, *, limit_exceeded=None):
    """Sequential bounded download, then decode locally (no remote seeks)."""
    limit = ONLINE_THUMBNAIL_LIMIT if size.width() <= 96 else 128 * 1024**2
    if entry.size > limit:
        raise ValueError(f'Online-Bild zu groß / Online image too large (limit {limit // 1024**2} MiB)')
    with tempfile.TemporaryDirectory(prefix='opencommander-image-') as temp:
        target = Path(temp) / 'image'
        if entry.thumbnail_share and size.width() <= 96:
            snapshot = download_online(entry, target, cancel, report, limit=limit, timeout=180, smb_thumbnail=True)
            image = read_image(target, size)
            if cancel.is_set():
                raise RuntimeError('Abgebrochen / Cancelled')
            verify_smb_thumbnail(entry.path, snapshot)
            return image
        target = download_online(entry, target, cancel, report, limit=limit, timeout=180,
                                 limit_exceeded=limit_exceeded)
        return read_image(target, size)


def icloud_thumbnail(main, entry, cancel):
    """Decode only bytes bracketed by the iCloud revision on the displayed row."""
    from .cloud_listing import provider_error
    from .cloud_trash import _environment, select, verify_read_selection
    from .external_cloud import remote_for
    from .icloud_transfer import scoped_config
    from .operations import SafetyError
    from .rclone_runtime import icloud_binary

    binary = icloud_binary()
    if not binary or entry.size > ONLINE_THUMBNAIL_LIMIT:
        raise OnlineSourceChanged
    try:
        selection = select(main, entry)
        if selection.profile['kind'] != 'iclouddrive':
            raise OnlineSourceChanged
        verify_read_selection(main, selection, cancel)
        with scoped_config(main, selection.profile) as config, tempfile.TemporaryDirectory(
                prefix='opencommander-icloud-thumbnail-') as temporary:
            target = Path(temporary) / 'image'
            command = [binary, '--config', str(config), 'copyto',
                       '--contimeout', '8s', '--timeout', '15s', '--retries', '1',
                       '--low-level-retries', '1', '--max-transfer', str(ONLINE_THUMBNAIL_LIMIT),
                       '--cutoff-mode', 'HARD', '--', remote_for(selection.profile, selection.relative), str(target)]
            with subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                  stderr=subprocess.PIPE, encoding='utf-8', env=_environment()) as process:
                deadline = time.monotonic() + ONLINE_IDLE_TIMEOUT
                try:
                    while not cancel.is_set() and time.monotonic() < deadline:
                        try:
                            _, error = process.communicate(timeout=.1)
                            break
                        except subprocess.TimeoutExpired:
                            continue
                    else:
                        raise TimeoutError(ONLINE_TIMEOUT_MESSAGE)
                finally:
                    if process.poll() is None:
                        process.kill()
                        process.communicate()
                if process.returncode:
                    raise provider_error(error, provider_kind='iclouddrive')
            if target.stat().st_size != entry.size:
                raise OnlineSourceChanged
            image = read_image(target, QSize(96, 64))
        verify_read_selection(main, selection, cancel)
        return image
    except SafetyError:
        raise OnlineSourceChanged from None


class SeekBar(QSlider):
    def mousePressEvent(self, event):
        if event.button() != Qt.LeftButton:
            return super().mousePressEvent(event)
        self.setSliderDown(True)
        self.mouseMoveEvent(event)

    def mouseMoveEvent(self, event):
        if self.isSliderDown():
            ratio = max(0, min(1, event.position().x() / max(1, self.width()-1)))
            self.setSliderPosition(round(self.maximum()*ratio))
        else:
            super().mouseMoveEvent(event)

    def mouseReleaseEvent(self, event):
        if event.button() == Qt.LeftButton:
            self.setSliderDown(False)
        else:
            super().mouseReleaseEvent(event)


def thumbnail(path, kind):
    if os.name == 'nt' and getattr(Path(path).lstat(), 'st_file_attributes', 0) & 0x441000:
        return QImage()
    if kind == 'video' and os.name == 'nt':
        import cv2
        video = cv2.VideoCapture(str(path), cv2.CAP_FFMPEG)
        try:
            ok, frame = video.read()
            if ok:
                height, width = frame.shape[:2]
                return QImage(frame.data, width, height, frame.strides[0], QImage.Format_BGR888).scaled(
                    96, 64, Qt.KeepAspectRatio, Qt.SmoothTransformation)
        finally:
            video.release()
        return QImage()
    if kind == 'image':
        return read_image(path, QSize(96, 64))
    if kind == 'video' and shutil.which('ffmpeg'):
        result = subprocess.run(['ffmpeg', '-v', 'error', '-nostdin', '-threads', '1',
                                 '-i', str(path), '-frames:v', '1', '-vf',
                                 'scale=96:64:force_original_aspect_ratio=decrease',
                                 '-threads', '1', '-f', 'image2pipe', '-vcodec', 'png', '-'],
                                capture_output=True, timeout=8, check=True, env=host_environment())
        return QImage.fromData(result.stdout)
    return QImage()


class ThumbnailCache:
    def __init__(self, main):
        self.main = main
        self.pool = QThreadPool(main)
        self.pool.setMaxThreadCount(2)
        self.remote_pool = QThreadPool(main) if os.name == 'nt' else self.pool
        self.remote_pool.setMaxThreadCount(2)
        self.cache = OrderedDict()
        self.pending = set()
        self.remote_jobs = {}
        self.failures = {}

    @staticmethod
    def key(entry):
        key = (str(entry.path), entry.size, entry.modified)
        return (*key, entry.thumbnail_version) if entry.thumbnail_version else key

    def get(self, entry, model, row):
        if getattr(self.main, "closing", False):
            return None
        kind = media_kind(entry.name)
        remote = getattr(model.pane, 'remote', False)
        share = entry.thumbnail_share if remote else ''
        if (entry.directory or entry.error or entry.member or kind not in ('image', 'video')
                or (share and entry.link)
                or (remote and (kind != 'image' or entry.size > ONLINE_THUMBNAIL_LIMIT))):
            return None
        key = self.key(entry)
        if key in self.cache and self.cache[key] is None and time.monotonic() >= self.failures.get(key, float('inf')):
            self.cache.pop(key)
            self.failures.pop(key, None)
        if key in self.cache:
            self.cache.move_to_end(key)
            return self.cache[key]
        # Only visible cells request icons; never queue an entire directory.
        if key in self.pending or (os.name != 'nt' and len(self.pending) >= 8):
            return None
        if remote:
            if len(self.remote_jobs) >= 2 or (share and any(job[2] == share for job in self.remote_jobs.values())):
                return None
        elif len(self.pending) - len(self.remote_jobs) >= 8:
            return None
        from .ui import Task
        self.pending.add(key)
        cancel = threading.Event()
        pane = model.pane
        generation = getattr(pane, 'generation', None)
        if remote:
            self.remote_jobs[key] = (pane, cancel, share)
        def load():
            if not remote:
                return thumbnail(entry.path, kind)
            if entry.thumbnail_version[:1] == ('icloud-etag',):
                return icloud_thumbnail(self.main, entry, cancel)
            return online_image(entry, QSize(96, 64), cancel,
                                lambda count, total: signals.progress.emit(
                                    min(99, count * 100 // total) if total else 0, entry.name))

        task = Task(load)
        signals = task.signals
        if remote:
            signals.progress.connect(lambda percent, name: pane.thumbnail_status.setText(
                f'Vorschaubilder laden / Loading thumbnails: {percent}% · {name}') if not cancel.is_set() else None, Qt.QueuedConnection)
        def done(image, error):
            self.pending.discard(key)
            self.remote_jobs.pop(key, None)
            if remote and not any(owner is pane for owner, _, _ in self.remote_jobs.values()):
                pane.thumbnail_status.clear()
            if not cancel.is_set():
                if (isinstance(error, OnlineSourceChanged) and generation == pane.generation
                        and entry.path not in pane.thumbnail_relist_attempted):
                    pane.thumbnail_relist_attempted.add(entry.path)
                    pane.refresh(automatic=True)
                    return
                self.cache[key] = QIcon(QPixmap.fromImage(image)) if not error and not image.isNull() else None
                if error:
                    self.failures[key] = time.monotonic() + 30
            while len(self.cache) > 256:
                evicted, _ = self.cache.popitem(last=False)
                self.failures.pop(evicted, None)
            # A changed directory/sort must not attach the image to the old row.
            for visible_pane in self.main.panes:
                visible_pane.table.viewport().update()
        signals.result.connect(done, Qt.QueuedConnection)
        self.main.start_background(task, pool=self.remote_pool if remote else self.pool)
        return None

    def cancel_remote(self, pane=None, *, keep=()):
        still_visible = False
        for key, (owner, cancel, _) in self.remote_jobs.items():
            if pane is not None and owner is not pane:
                continue
            if key in keep:
                still_visible |= not cancel.is_set()
            else:
                cancel.set()
        if pane is not None and not still_visible:
            pane.thumbnail_status.clear()


class MediaViewer(QDialog):
    def __init__(self, main, entries, index):
        super().__init__(main)
        self.setAttribute(Qt.WA_DeleteOnClose)
        self.main, self.entries, self.index = main, entries, index
        self.generation = 0
        self.closed = False
        self.load_cancel = threading.Event()
        self.current_image = QImage()
        self.media_cache = None
        self.resize(1040, 760)
        layout = QVBoxLayout(self)
        self.caption = QLabel()
        layout.addWidget(self.caption)
        self.stack = QStackedWidget()
        self.image_label = QLabel()
        self.image_label.setAlignment(Qt.AlignCenter)
        self.image_label.setMinimumSize(1, 1)
        self.stack.addWidget(self.image_label)
        self.video = QVideoWidget()
        self.stack.addWidget(self.video)
        layout.addWidget(self.stack, 1)
        self.message = QLabel()
        self.message.setWordWrap(True)
        layout.addWidget(self.message)
        self.download_progress = QProgressBar()
        self.download_progress.setRange(0, 0)
        self.download_progress.hide()
        layout.addWidget(self.download_progress)
        self.cancel_download = QPushButton('Laden abbrechen' if main.language == 'de' else 'Cancel download')
        self.cancel_download.hide()
        self.cancel_download.clicked.connect(self.load_cancelled)
        layout.addWidget(self.cancel_download)
        self.retry_load = QPushButton('Erneut laden' if main.language == 'de' else 'Retry')
        self.retry_load.setObjectName('previewRetry')
        self.retry_load.hide()
        self.retry_load.clicked.connect(self.load)
        layout.addWidget(self.retry_load)
        self.download_idle = QTimer(self)
        self.download_idle.setSingleShot(True)
        self.download_idle.setTimerType(Qt.PreciseTimer)
        self.download_idle.setInterval(ONLINE_IDLE_TIMEOUT * 1000)
        self.download_idle.timeout.connect(lambda: self.stop_download(ONLINE_TIMEOUT_MESSAGE))
        self.player = QMediaPlayer(self)
        self.audio = QAudioOutput(self)
        self.audio.setVolume(0.6)
        self.player.setAudioOutput(self.audio)
        self.player.setVideoOutput(self.video)
        self.player.errorOccurred.connect(lambda *args: self.message.setText(self.player.errorString()))
        self.player.playbackStateChanged.connect(lambda state: self.play.setText('Ⅱ' if state == QMediaPlayer.PlayingState else '▶'))
        controls = QHBoxLayout()
        self.previous = QPushButton('←')
        self.previous.setAccessibleName('Previous media')
        self.delete_button = QPushButton('In Papierkorb' if main.language == 'de' else 'Move to trash')
        self.delete_button.setObjectName('previewTrash')
        self.delete_button.clicked.connect(self.trash_current)
        self.deleting = False
        self.next = QPushButton('→')
        self.next.setAccessibleName('Next media')
        self.play = QPushButton('▶')
        self.previous.clicked.connect(lambda: self.step(-1))
        self.next.clicked.connect(lambda: self.step(1))
        self.play.clicked.connect(self.toggle_play)
        self.seek = SeekBar(Qt.Horizontal)
        self.seek.setAccessibleName('Playback position')
        self.seek.sliderMoved.connect(self.player.setPosition)
        self.player.durationChanged.connect(lambda duration: self.seek.setRange(0, min(duration, 2147483647)))
        self.player.positionChanged.connect(lambda position: self.seek.setValue(position) if not self.seek.isSliderDown() else None)
        for widget in (self.previous, self.play, self.seek, self.next, self.delete_button):
            controls.addWidget(widget)
        layout.addLayout(controls)
        for key, callback in [('Left', lambda: self.step(-1)), ('Right', lambda: self.step(1)), ('Space', self.toggle_play), ('Delete', self.trash_current)]:
            shortcut = QShortcut(QKeySequence(key), self)
            shortcut.setContext(Qt.WindowShortcut)
            shortcut.activated.connect(callback)
        self.load()

    def step(self, delta):
        if self.deleting:
            return
        index = self.index + delta
        if 0 <= index < len(self.entries):
            self.index = index
            self.load()

    def load(self):
        from .ui import Task
        if self.closed or self.deleting:
            return
        self.retry_load.hide()
        self.load_cancel.set()
        self.load_cancel = threading.Event()
        cancel = self.load_cancel
        self.generation += 1
        generation = self.generation
        entry = self.entries[self.index]
        kind = media_kind(entry.name)
        from .filesystem import remote_location
        remote = not entry.member and remote_location(entry.path)
        remote_image = kind == 'image' and remote
        remote_playback = kind in ('video', 'audio') and remote
        self.download_idle.stop()
        if remote:
            self.download_idle.start()
        self.download_progress.setVisible(remote)
        self.cancel_download.setVisible(remote)
        self.cancel_download.setEnabled(True)
        self.download_progress.setRange(0, 0)
        self.delete_button.setEnabled(not entry.member and not self.main.closing and not (self.main.busy and not self.main.operation_running))
        self.player.stop()
        self.player.setSource(QUrl())
        self.seek.setSliderDown(False)
        self.seek.setRange(0, 0)
        self.seek.setValue(0)
        self.clear_media_cache()
        started = time.monotonic()
        def report(count, total):
            elapsed = max(0.1, time.monotonic() - started)
            label = f'{count / 1024**2:.1f} / {total / 1024**2:.1f} MiB · {human_duration(elapsed, self.main.language)} · {count / elapsed / 1024**2:.1f} MiB/s'
            task.signals.progress.emit(min(99, count * 100 // total) if total else 0, label)
        self.current_image = QImage()
        self.image_label.clear()
        self.stack.setCurrentWidget(self.image_label)
        self.message.setText(('Online-Medium wird zwischengespeichert. Wiedergabe startet nach dem Laden …' if self.main.language == 'de' else 'Caching online media. Playback starts after download …') if remote_playback else ('Laden …' if self.main.language == 'de' else 'Loading …'))
        self.setWindowTitle(entry.name)
        self.caption.setText(f'{self.index + 1} / {len(self.entries)}  ·  {entry.name}')
        self.previous.setEnabled(self.index > 0)
        self.next.setEnabled(self.index + 1 < len(self.entries))
        self.play.setEnabled(False)
        self.seek.setEnabled(False)
        self.play.setVisible(kind == 'video')
        self.seek.setVisible(kind == 'video')
        def work():
            if self.closed or generation != self.generation:
                return None
            if remote_image:
                return entry.path, online_image(
                    entry, QSize(2560, 1600), cancel, report, limit_exceeded=task.signals.early_failure.emit), None
            cache = None
            try:
                path = entry.path
                if remote_playback or entry.member:
                    # The worker owns the file until its I/O has completed.
                    cache = tempfile.TemporaryDirectory(prefix='opencommander-media-')
                    directory = Path(cache.name)
                    if entry.member:
                        path = self.main.materialize(entry, directory=directory)
                    else:
                        path = download_online(entry, directory / ('preview' + entry.path.suffix), cancel, report,
                                               limit_exceeded=task.signals.early_failure.emit)
                image = read_image(path, QSize(2560, 1600)) if kind == 'image' else None
                return path, image, cache
            except Exception:
                if cache is not None:
                    cache.cleanup()
                raise
        task = Task(work)
        def downloading(percent, label):
            if not self.closed and generation == self.generation:
                self.download_idle.start()
                self.download_progress.setRange(0, 100 if entry.size else 0)
                self.download_progress.setValue(percent)
                self.message.setText(('Medium herunterladen: ' if self.main.language == 'de' else 'Downloading media: ') + f'{percent}% · ' + label)
        def limit_exceeded(message):
            if not self.closed and generation == self.generation:
                self.stop_download(message)

        task.signals.progress.connect(downloading, Qt.QueuedConnection)
        task.signals.early_failure.connect(limit_exceeded, Qt.QueuedConnection)
        self.main.tasks.add(task)
        def done(value, error):
            # The worker and its callbacks capture each other. Disconnect once
            # the last queued result arrives so the image can be released.
            task.signals.result.disconnect(done)
            task.signals.progress.disconnect(downloading)
            task.signals.early_failure.disconnect(limit_exceeded)
            self.main.tasks.discard(task)
            if self.closed or generation != self.generation:
                if value is not None and value[2] is not None:
                    value[2].cleanup()
                return
            self.download_idle.stop()
            self.download_progress.hide()
            self.cancel_download.hide()
            self.message.setText(str(error) if error else '')
            self.retry_load.setVisible(bool(error))
            if error or value is None:
                return
            path, image, self.media_cache = value
            if kind == 'image':
                self.current_image = image
                self.fit_image()
            else:
                self.stack.setCurrentWidget(self.video if kind == 'video' else self.image_label)
                if kind == 'audio':
                    self.image_label.setText('♫\n' + entry.name)
                self.play.setEnabled(True)
                self.seek.setEnabled(True)
                self.player.setSource(QUrl.fromLocalFile(str(path)))
                self.player.play()
        task.signals.result.connect(done, Qt.QueuedConnection)
        self.main.pool.start(task)

    def trash_current(self):
        if self.closed or self.deleting or self.main.closing or (self.main.busy and not self.main.operation_running):
            return
        entry = self.entries[self.index]
        if entry.member:
            self.message.setText(self.main.tr_key('zip_readonly'))
            return
        confirmed = self.main.confirm_removal([entry], self)
        if not confirmed:
            return
        paths, selections = confirmed
        self.deleting = True
        self.load_cancel.set()
        self.generation += 1
        self.player.stop()
        self.player.setSource(QUrl())
        self.delete_button.setEnabled(False)
        self.previous.setEnabled(False)
        self.next.setEnabled(False)
        def finished(value, error):
            self.deleting = False
            if self.closed:
                return
            if error:
                self.load()
                self.message.setText(str(error))
                return
            self.entries = [item for item in self.entries if item.path != entry.path]
            if not self.entries:
                self.close()
                return
            self.index = min(self.index, len(self.entries) - 1)
            self.load()
        self.main.run_trash(paths, finished, selections=selections)

    def fit_image(self):
        if not self.current_image.isNull():
            self.image_label.setPixmap(QPixmap.fromImage(self.current_image).scaled(
                self.stack.size(), Qt.KeepAspectRatio, Qt.SmoothTransformation))

    def resizeEvent(self, event):
        super().resizeEvent(event)
        self.fit_image()

    def toggle_play(self):
        if self.play.isEnabled():
            self.player.pause() if self.player.playbackState() == QMediaPlayer.PlayingState else self.player.play()

    def load_cancelled(self):
        self.stop_download('Laden abgebrochen.' if self.main.language == 'de' else 'Download cancelled.')

    def stop_download(self, message):
        # A remote filesystem can keep a terminated helper blocked in I/O.
        # Keep cleanup in the worker, while the viewer discards the old result.
        self.download_idle.stop()
        self.load_cancel.set()
        self.generation += 1
        self.download_progress.hide()
        self.cancel_download.hide()
        self.message.setText(message)
        self.retry_load.show()

    def clear_media_cache(self):
        if self.media_cache is not None:
            self.media_cache.cleanup()
            self.media_cache = None

    def shutdown(self):
        self.closed = True
        self.download_idle.stop()
        self.load_cancel.set()
        self.generation += 1
        self.player.stop()
        self.player.setSource(QUrl())
        self.clear_media_cache()
        self.current_image = QImage()
        self.image_label.clear()

    def closeEvent(self, event):
        self.shutdown()
        super().closeEvent(event)

    def reject(self):
        self.shutdown()
        super().reject()
