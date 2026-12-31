"""Bounded asynchronous thumbnails and an in-app image/audio/video browser."""
from collections import OrderedDict
from functools import lru_cache, partial
import os
from pathlib import Path
import shutil
import subprocess
import json
import stat
import tempfile
import threading
import time

from PySide6.QtCore import QEvent, QFile, QFileDevice, QIODevice, Qt, QSize, QUrl, QThreadPool, QMetaObject, QTimer, Q_ARG
from PySide6.QtGui import QImageReader, QImage, QPixmap, QIcon, QPalette, QPainter, QShortcut, QKeySequence
from PySide6.QtWidgets import (QDialog, QVBoxLayout, QHBoxLayout, QLabel, QPushButton,
                              QStackedWidget, QSlider, QProgressBar, QStyle, QStyleOptionSlider)
from PySide6.QtMultimedia import QMediaPlayer, QAudioOutput
from PySide6.QtMultimediaWidgets import QVideoWidget
from .controls import ActionRow, size_desktop_dialog
from .desktop import host_environment, preview_source_stamp, read_only_helper, stop_read_helper
from .media_fetch import MediaVersionChanged
from .operations import PreviewSelectionChanged
from .formatting import human_duration
from .path_probe import file_stamp
from .platform_support import native_path

IMAGES = {'.jpg', '.jpeg', '.png', '.gif', '.webp', '.bmp', '.tif', '.tiff', '.svg', '.heic', '.avif'}
VIDEOS = {'.mp4', '.mov', '.mkv', '.webm', '.avi', '.m4v', '.mpeg', '.mpg'}
AUDIO = {'.mp3', '.wav', '.ogg', '.flac', '.m4a', '.aac', '.opus', '.wma'}
THUMBNAIL_LIMIT = 32 * 1024**2
IMAGE_DECODER_LIMIT_MIB = 64


@lru_cache(maxsize=1)
def supported_image_suffixes():
    return {bytes(value).decode().lower() for value in QImageReader.supportedImageFormats()}


def media_kind(path):
    suffix = Path(path).suffix.lower()
    if suffix in IMAGES or suffix.lstrip('.') in supported_image_suffixes():
        return 'image'
    return 'video' if suffix in VIDEOS else 'audio' if suffix in AUDIO else None


def read_image(path, size, *, expected=None):
    source = native_path(path)
    flags = os.O_RDONLY | getattr(os, 'O_NONBLOCK', 0) | getattr(os, 'O_BINARY', 0)
    descriptor = os.open(source, flags)
    device = QFile(str(source))
    try:
        opened = os.fstat(descriptor)
        before = file_stamp(opened)
        if before[2] != stat.S_IFREG:
            raise ValueError('Image preview requires a regular file')
        if expected is not None and tuple(before) != tuple(expected):
            raise MediaVersionChanged()
        if not device.open(descriptor, QIODevice.ReadOnly, QFileDevice.DontCloseHandle):
            raise OSError(device.errorString())
        reader = QImageReader(device)
        reader.setAllocationLimit(IMAGE_DECODER_LIMIT_MIB)
        reader.setAutoTransform(True)
        original = reader.size()
        if original.isValid() and (original.width() > size.width() or original.height() > size.height()):
            reader.setScaledSize(original.scaled(size, Qt.KeepAspectRatio))
        image = reader.read()
        after = os.fstat(descriptor)
        if file_stamp(after) != before or after.st_ctime_ns != opened.st_ctime_ns:
            raise MediaVersionChanged()
        if image.isNull():
            # Qt's decoder budget uses at least 32 bits per pixel. Some formats
            # can decode at the requested scale, so only annotate a failed read.
            if original.isValid() and original.width() * original.height() * 4 > IMAGE_DECODER_LIMIT_MIB * 1024**2:
                raise ValueError(
                    f'Bild konnte innerhalb des Decoderlimits ({IMAGE_DECODER_LIMIT_MIB} MiB) nicht gelesen werden / '
                    f'Could not decode image within the {IMAGE_DECODER_LIMIT_MIB} MiB decoder limit. '
                    f'{reader.errorString()}'
                )
            raise ValueError(reader.errorString())
        if image.width() > size.width() or image.height() > size.height():
            return image.scaled(size, Qt.KeepAspectRatio, Qt.SmoothTransformation)
        return image
    finally:
        device.close()
        os.close(descriptor)



def download_online(entry, target, cancel, report=lambda *_: None, *, limit=2 * 1024**3, timeout=900, idle_timeout=30):
    """Isolate remote reads in a cancellable process; preserve the file suffix for playback."""
    if entry.size > limit:
        raise ValueError(f'Online-Medium zu groß / Online media too large (limit {limit // 1024**2} MiB)')
    if cancel.is_set():
        raise RuntimeError('Abgebrochen / Cancelled')
    from .platform_support import helper_command
    target = Path(target)
    from .filesystem import gvfs_ftp_location

    cancellable_ftp = (Path(__file__).with_name('gvfs_ftp_target').is_file() and
                       gvfs_ftp_location(entry.path))
    request = json.dumps(dict(source=str(native_path(entry.path)), target=str(target), limit=limit,
                              size=entry.size, expected=entry.file_stamp)).encode()
    command = helper_command('gvfs_ftp_media' if cancellable_ftp else 'media_fetch')
    process = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                               env=host_environment())
    activity = time.monotonic()
    deadline = activity + timeout
    count = 0
    try:
        while True:
            if cancel.is_set():
                raise RuntimeError('Abgebrochen / Cancelled')
            remaining = min(deadline, activity + idle_timeout) - time.monotonic()
            if remaining <= 0:
                raise TimeoutError('Online-Medium: Zeitüberschreitung / Online media timed out')
            try:
                output, _ = process.communicate(input=request, timeout=min(0.1, remaining))
                break
            except subprocess.TimeoutExpired:
                request = None
                try:
                    current = target.stat().st_size
                except FileNotFoundError:
                    continue
                # Windows buffers the helper's stdout until it exits. The
                # private cache file reports bytes already written on both OSes.
                if current > count:
                    count = current
                    activity = time.monotonic()
                    report(count, entry.size)
        lines = output.splitlines()
        result = json.loads(lines[-1]) if lines else {}
        if result.get('changed'):
            raise MediaVersionChanged()
        if process.returncode or not result.get('done'):
            raise RuntimeError(result.get('error', 'Online media download failed'))
        if cancel.is_set():
            raise RuntimeError('Abgebrochen / Cancelled')
        report(result['bytes'], entry.size)
        return target
    finally:
        if cancellable_ftp and process.poll() is None:
            process.terminate()
            try:
                process.wait(timeout=1)
            except subprocess.TimeoutExpired:
                pass
        stop_read_helper(process)


def online_image(entry, size, cancel, report=lambda *_: None, *, reader=None):
    """Sequential bounded download, then decode locally (no remote seeks)."""
    limit = THUMBNAIL_LIMIT if size.width() <= 96 else 128 * 1024**2
    if entry.size > limit:
        raise ValueError(f'Online-Bild zu groß / Online image too large (limit {limit // 1024**2} MiB)')
    with tempfile.TemporaryDirectory(prefix='opencommander-image-') as temp:
        if reader is not None:
            miniature = size.width() <= 96
            return reader(entry, Path(temp) / 'image', cancel, report, limit=limit,
                          timeout=30 if miniature else 180, idle_timeout=10 if miniature else 30,
                          decode=lambda target: read_image(target, size))
        fresh_ftp_version = None
        if size.width() > 96 and Path(__file__).with_name('gvfs_ftp_target').is_file():
            from .filesystem import gvfs_ftp_location

            if gvfs_ftp_location(entry.path):
                request = dict(action='list-version', source=str(entry.path))
                fresh_ftp_version = read_only_helper('gvfs_ftp_media', request, cancel, timeout=8)['version']
                if fresh_ftp_version is None or fresh_ftp_version['size'] != entry.size:
                    raise MediaVersionChanged()
        target = download_online(entry, Path(temp) / 'image', cancel, report, limit=limit, timeout=180)
        image = read_image(target, size)
        if fresh_ftp_version is not None:
            current_ftp_version = read_only_helper('gvfs_ftp_media', request, cancel, timeout=8)['version']
            if current_ftp_version != fresh_ftp_version:
                raise MediaVersionChanged()
        if entry.file_stamp is not None:
            current = preview_source_stamp(entry.path, cancel, remote=True)
            if current != list(entry.file_stamp):
                raise MediaVersionChanged()
        return image


def thumbnail(path, kind, cancel=None):
    if kind == 'image':
        return read_image(path, QSize(96, 64))
    binary = shutil.which('ffmpeg') if kind == 'video' else None
    if not binary or cancel is not None and cancel.is_set():
        return QImage()
    command = [binary, '-v', 'error', '-nostdin', '-threads', '1',
               '-i', str(path), '-frames:v', '1', '-vf', 'scale=96:64:force_original_aspect_ratio=decrease',
               '-threads', '1', '-f', 'image2pipe', '-vcodec', 'png', '-']
    process = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                               env=host_environment())
    deadline = time.monotonic() + 8
    try:
        while cancel is None or not cancel.is_set():
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise TimeoutError('Video thumbnail timed out')
            try:
                output, _ = process.communicate(timeout=min(0.1, remaining))
            except subprocess.TimeoutExpired:
                continue
            if process.returncode:
                raise ValueError('Video thumbnail could not be read')
            return QImage.fromData(output)
        return QImage()
    finally:
        stop_read_helper(process)


def playback_time(milliseconds):
    minutes, seconds = divmod(max(0, milliseconds) // 1000, 60)
    hours, minutes = divmod(minutes, 60)
    return f'{hours}:{minutes:02d}:{seconds:02d}' if hours else f'{minutes}:{seconds:02d}'


class Timeline(QSlider):
    """Use absolute pointer positions while leaving keyboard input to Qt."""

    def pointer_position(self, event):
        style = self.style()
        option = QStyleOptionSlider()
        self.initStyleOption(option)
        handle = style.subControlRect(QStyle.CC_Slider, option, QStyle.SC_SliderHandle, self)
        groove = style.subControlRect(QStyle.CC_Slider, option, QStyle.SC_SliderGroove, self)
        span = max(1, groove.width() - handle.width())
        offset = round(event.position().x() - groove.x() - handle.width()/2)
        self.setSliderPosition(QStyle.sliderValueFromPosition(
            self.minimum(), self.maximum(), offset, span, option.upsideDown))

    def mousePressEvent(self, event):
        if event.button() == Qt.LeftButton:
            self.setSliderDown(True)
            self.pointer_position(event)
            event.accept()
        else:
            super().mousePressEvent(event)

    def mouseMoveEvent(self, event):
        if self.isSliderDown() and event.buttons() & Qt.LeftButton:
            self.pointer_position(event)
            event.accept()
        else:
            super().mouseMoveEvent(event)

    def mouseReleaseEvent(self, event):
        if self.isSliderDown() and event.button() == Qt.LeftButton:
            self.pointer_position(event)
            self.setSliderDown(False)
            event.accept()
        else:
            super().mouseReleaseEvent(event)


class ThumbnailCache:
    def __init__(self, main):
        self.main = main
        self.local_pool = QThreadPool(main)
        self.local_pool.setMaxThreadCount(2)
        self.online_pool = QThreadPool(main)
        self.online_pool.setMaxThreadCount(2)
        self.cache = OrderedDict()
        self.pending = {}
        self.failures = {}
        self.visibility_timer = QTimer(main)
        self.visibility_timer.setSingleShot(True)
        self.visibility_timer.timeout.connect(self.cancel_offscreen)

    @staticmethod
    def eligible(entry, pane):
        if (entry.directory or entry.link or entry.error or entry.member or entry.google_native or
                entry.size < 0):
            return None
        kind = media_kind(entry.name)
        if kind == 'image' and entry.size <= THUMBNAIL_LIMIT:
            return kind
        if kind == 'video' and not pane.remote and entry.cloud_stamp is None:
            return kind
        return None

    @staticmethod
    def key(entry, pane):
        if entry.thumbnail_revision == '':
            version = ('listing', pane.number, pane.generation)
        elif entry.cloud_stamp is not None:
            version = ('cloud', json.dumps(entry.cloud_stamp, sort_keys=True), entry.thumbnail_revision)
        elif (mount := getattr(pane, 'smb_thumbnail_mount', None)) is not None:
            # SMB can report identical timestamps and identity after an overwrite.
            # A fresh listing must fetch the image again.
            version = ('smb-listing', mount, pane.number, pane.generation)
        elif entry.file_stamp is not None:
            version = ('file', entry.file_stamp)
        else:
            # Shares without stable revision metadata only reuse thumbnails
            # within the current listing, even if size and mtime match later.
            version = ('listing', pane.number, pane.generation)
        return entry.path, entry.size, entry.modified, version

    def schedule_visibility_check(self, *_):
        if self.pending and not self.main.closing:
            self.visibility_timer.start(0)

    def visible_keys(self, pane):
        if not pane.table.isVisible() or not pane.loading_bar.isHidden():
            return set()
        table = pane.table
        first = table.rowAt(0)
        last = table.rowAt(table.viewport().height() - 1)
        if first < 0:
            return set()
        if last < 0:
            last = pane.proxy.rowCount() - 1
        return {self.key(entry, pane) for row in range(first, last + 1)
                if (entry := pane.entry_at(pane.proxy.index(row, 0))) and self.eligible(entry, pane)}

    def cancel_offscreen(self):
        if not self.pending or self.main.closing:
            return
        wanted = set().union(*(self.visible_keys(pane) for pane in self.main.panes))
        self.cancel_matching(lambda key, owner: key not in wanted)

    def cancel_matching(self, predicate):
        affected = set()
        for key, (owner, cancel, remote, _) in self.pending.items():
            if predicate(key, owner):
                cancel.set()
                if remote:
                    affected.add(owner)
        for owner in affected:
            self.update_status(owner)

    def update_status(self, pane, percent=None, name=''):
        if not any(owner is pane and remote and not cancel.is_set()
                   for owner, cancel, remote, _ in self.pending.values()):
            pane.thumbnail_status.clear()
        elif percent is not None:
            progress = f'{percent}% · ' if percent >= 0 else ''
            title = 'Vorschaubilder laden' if self.main.language == 'de' else 'Loading thumbnails'
            pane.thumbnail_status.setText(f'{title}: {progress}{name}')

    def get(self, entry, model, row):
        if getattr(self.main, "closing", False):
            return None
        pane = model.pane
        kind = self.eligible(entry, pane)
        if not kind:
            return None
        key = self.key(entry, pane)
        if key in self.cache and self.cache[key] is None and time.monotonic() >= self.failures.get(key, float('inf')):
            self.cache.pop(key)
            self.failures.pop(key, None)
        if key in self.cache:
            self.cache.move_to_end(key)
            return self.cache[key]
        # Model consumers can ask for decorations offscreen. Do not let those
        # requests or queued work from an earlier viewport take a worker slot.
        if (key in self.pending or not pane.table.isVisible() or not pane.loading_bar.isHidden()):
            return None
        index = pane.proxy.mapFromSource(model.index(row, 0))
        if not index.isValid() or not pane.table.visualRect(index).intersects(pane.table.viewport().rect()):
            return None
        from .ui import Task
        from . import cloud_read
        from .path_probe import preview_file_stamp
        profile = cloud_read.profile_for(self.main, entry)
        server_profile = cloud_read.server_image_profile(self.main, entry) if profile is None and pane.remote else None
        remote = pane.remote or profile is not None
        if remote and kind == 'video':
            return None
        pool = self.online_pool if remote else self.local_pool
        if sum(online == remote for _, _, online, _ in self.pending.values()) >= pool.maxThreadCount():
            return None
        smb = pane.smb_thumbnail_mount if profile is None else None
        if smb is not None and any(mount == smb for _, _, _, mount in self.pending.values()):
            return None
        cancel = threading.Event()
        generation = pane.generation
        self.pending[key] = pane, cancel, remote, smb

        def work():
            if cancel.is_set():
                return QImage()
            if entry.cloud_stamp and profile is None:
                return QImage()
            if remote:
                def report(count, total):
                    task.signals.progress.emit(min(99, count * 100 // total) if total > 0 else -1, entry.name)

                if profile is not None:
                    return online_image(entry, QSize(96, 64), cancel, report,
                                        reader=partial(cloud_read.preview, self.main, profile))
                if server_profile is not None:
                    return online_image(entry, QSize(96, 64), cancel, report,
                                        reader=partial(cloud_read.server_image, self.main, server_profile))
                return online_image(entry, QSize(96, 64), cancel, report)
            path = native_path(entry.path)
            if entry.file_stamp is not None and preview_file_stamp(path) != list(entry.file_stamp):
                return QImage()
            image = thumbnail(path, kind, cancel=cancel)
            if entry.file_stamp is not None and preview_file_stamp(path) != list(entry.file_stamp):
                return QImage()
            return image

        task = Task(work)
        if remote:
            def progress(percent, name):
                if not cancel.is_set() and entry.path.parent == pane.directory and pane.loading_bar.isHidden():
                    self.update_status(pane, percent, name)
            task.signals.progress.connect(progress, Qt.QueuedConnection)
        self.main.tasks.add(task)
        def done(image, error):
            self.pending.pop(key, None)
            if remote:
                self.update_status(pane)
            self.main.tasks.discard(task)
            if not cancel.is_set():
                self.cache[key] = QIcon(QPixmap.fromImage(image)) if not error and not image.isNull() else None
                if error:
                    self.failures[key] = time.monotonic() + 30
            while len(self.cache) > 256:
                evicted, _ = self.cache.popitem(last=False)
                self.failures.pop(evicted, None)
            if smb is not None and not cancel.is_set() and isinstance(error, MediaVersionChanged):
                pane.retry_smb_thumbnail(entry.path, generation)
            # A changed directory/sort must not attach the image to the old row.
            for visible_pane in self.main.panes:
                visible_pane.table.viewport().update()
        task.signals.result.connect(done, Qt.QueuedConnection)
        pool.start(task)
        return None

    def has_running_tasks(self):
        return bool(self.local_pool.activeThreadCount() or self.online_pool.activeThreadCount())

    def reload_directory(self, directory):
        self.cancel_matching(lambda key, owner: key[0].parent == directory)
        for key in [key for key in self.cache if key[0].parent == directory]:
            self.cache.pop(key)
            self.failures.pop(key, None)

    def cancel_for_pane(self, pane=None):
        if not self.pending:
            return
        if pane is None:
            self.cancel_matching(lambda key, owner: True)
            return
        also_visible = set().union(*(self.visible_keys(other) for other in self.main.panes if other is not pane))
        self.cancel_matching(lambda key, owner: owner is pane and key not in also_visible)
        pane.thumbnail_status.clear()


class MediaViewer(QDialog):
    def __init__(self, main, entries, index):
        super().__init__(main)
        self.setAttribute(Qt.WA_DeleteOnClose)
        self.main, self.entries, self.index = main, entries, index
        self.setLayoutDirection(main.layoutDirection())
        self.generation = 0
        self.closed = False
        self.load_cancel = threading.Event()
        self.current_image = QImage()
        self.file_proof = None
        self.media_cache = None
        self.cache_in_player = False
        self.retired_caches = []
        size_desktop_dialog(self, 1040, 760)
        layout = QVBoxLayout(self)
        self.caption = QLabel()
        self.caption.setTextFormat(Qt.PlainText)
        self.caption.setWordWrap(True)
        layout.addWidget(self.caption)
        navigation = ActionRow()
        self.previous = QPushButton('←')
        self.previous.setAccessibleName(main.tr_key('media_previous'))
        self.next = QPushButton('→')
        self.next.setAccessibleName(main.tr_key('media_next'))
        self.delete_button = QPushButton()
        self.delete_button.setObjectName('previewTrash')
        close_button = QPushButton(main.tr_key('close'))
        self.previous.clicked.connect(lambda: self.step(-1))
        self.next.clicked.connect(lambda: self.step(1))
        self.delete_button.clicked.connect(self.trash_current)
        close_button.clicked.connect(self.close)
        for button in (close_button, self.previous, self.next, self.delete_button):
            button.setAutoDefault(False)
            navigation.addWidget(button)
        layout.addLayout(navigation)
        self.deleting = False
        self.stack = QStackedWidget()
        self.image_label = QLabel()
        self.image_label.setTextFormat(Qt.PlainText)
        self.image_label.setAlignment(Qt.AlignCenter)
        self.image_label.setMinimumSize(1, 1)
        self.stack.addWidget(self.image_label)
        self.video = QVideoWidget()
        self.stack.addWidget(self.video)
        layout.addWidget(self.stack, 1)
        self.message = QLabel()
        self.message.setTextFormat(Qt.PlainText)
        self.message.setWordWrap(True)
        layout.addWidget(self.message)
        self.download_progress = QProgressBar()
        self.download_progress.setRange(0, 0)
        self.download_progress.hide()
        layout.addWidget(self.download_progress)
        self.cancel_download = QPushButton(main.tr_key('media_cancel_download'))
        self.cancel_download.setAutoDefault(False)
        self.cancel_download.hide()
        self.cancel_download.clicked.connect(self.load_cancelled)
        layout.addWidget(self.cancel_download)
        self.retry = QPushButton(main.tr_key('media_retry'))
        self.retry.setAutoDefault(False)
        self.retry.hide()
        self.retry.clicked.connect(lambda: self.load())
        layout.addWidget(self.retry)
        self.player = QMediaPlayer(self)
        self.audio = QAudioOutput(self)
        self.player.setAudioOutput(self.audio)
        self.player.setVideoOutput(self.video)
        self.player.sourceChanged.connect(self.release_playback_caches)
        self.player.errorOccurred.connect(self.playback_failed)
        self.player.playbackStateChanged.connect(self.update_playback_button)
        controls = QHBoxLayout()
        self.play = QPushButton('▶')
        self.play.setAutoDefault(False)
        self.play.clicked.connect(self.toggle_play)
        self.update_playback_button(QMediaPlayer.StoppedState)
        self.seek = Timeline(Qt.Horizontal)
        self.seek.setAccessibleName(main.tr_key('media_position'))
        self.seek.setSingleStep(1000)
        self.seek.setLayoutDirection(Qt.LeftToRight)
        self.seek.actionTriggered.connect(lambda _: self.seek_to(self.seek.sliderPosition()))
        self.playback_clock = QLabel()
        self.player.durationChanged.connect(self.update_playback_range)
        self.player.positionChanged.connect(self.update_playback_position)
        controls.addWidget(self.play)
        controls.addWidget(self.seek, 1)
        controls.addWidget(self.playback_clock)
        self.mute = QPushButton()
        self.mute.setAutoDefault(False)
        self.mute.setCheckable(True)
        self.volume = QSlider(Qt.Horizontal)
        self.volume.setRange(0, 100)
        self.volume.setSingleStep(5)
        self.volume.setFixedWidth(85)
        self.volume.setLayoutDirection(Qt.LeftToRight)
        self.volume.setAccessibleName(main.tr_key('media_volume'))
        self.volume.setToolTip(self.volume.accessibleName())
        self.volume.setValue(main.settings.value('preview_volume', 60, type=int))
        self.mute.setChecked(main.settings.value('preview_muted', False, type=bool))
        self.audio.setVolume(self.volume.value() / 100)
        self.audio.setMuted(self.mute.isChecked())
        self.update_mute_label(self.mute.isChecked())
        self.mute.toggled.connect(self.mute_audio)
        self.volume.valueChanged.connect(self.set_volume)
        for control in (self.seek, self.volume, self.mute):
            control.installEventFilter(self)
        controls.addWidget(self.mute)
        controls.addWidget(self.volume)
        layout.addLayout(controls)
        for key, callback in [('Left', lambda: self.step(-1)), ('Right', lambda: self.step(1)), ('Space', self.toggle_play), ('Delete', self.trash_current)]:
            shortcut = QShortcut(QKeySequence(key), self)
            shortcut.setContext(Qt.WindowShortcut)
            shortcut.activated.connect(callback)
        self.load()

    def eventFilter(self, watched, event):
        if event.type() == QEvent.ShortcutOverride and (
                (watched in (self.seek, self.volume) and event.key() in (Qt.Key_Left, Qt.Key_Right)) or
                (watched is self.mute and event.key() == Qt.Key_Space)):
            event.accept()
            return True
        return super().eventFilter(watched, event)

    def set_volume(self, percent):
        self.main.settings.setValue('preview_volume', percent)
        QMetaObject.invokeMethod(self.audio, 'setVolume', Qt.QueuedConnection, Q_ARG('float', percent / 100))

    def mute_audio(self, muted):
        self.main.settings.setValue('preview_muted', muted)
        self.update_mute_label(muted)
        QMetaObject.invokeMethod(self.audio, 'setMuted', Qt.QueuedConnection, Q_ARG(bool, muted))

    def update_mute_label(self, muted):
        icon = QStyle.SP_MediaVolumeMuted if muted else QStyle.SP_MediaVolume
        picture = self.style().standardIcon(icon).pixmap(self.mute.iconSize())
        if not picture.isNull():
            with QPainter(picture) as painter:
                painter.setCompositionMode(QPainter.CompositionMode_SourceIn)
                painter.fillRect(picture.rect(), self.mute.palette().color(QPalette.ButtonText))
        self.mute.setIcon(QIcon(picture))
        label = self.main.tr_key('media_unmute' if muted else 'media_mute')
        self.mute.setAccessibleName(label)
        self.mute.setToolTip(label)

    def changeEvent(self, event):
        super().changeEvent(event)
        if event.type() == QEvent.PaletteChange and hasattr(self, 'mute'):
            self.update_mute_label(self.mute.isChecked())

    def step(self, delta):
        if self.deleting:
            return
        index = self.index + delta
        if 0 <= index < len(self.entries):
            self.index = index
            self.load()

    def load(self, *, warning=''):
        from . import cloud_read, cloud_trash
        from .operations import SafetyError
        from .ui import Task
        self.load_cancel.set()
        self.load_cancel = threading.Event()
        cancel = self.load_cancel
        self.generation += 1
        generation = self.generation
        entry = self.entries[self.index]
        kind = media_kind(entry.name)
        from .filesystem import remote_location
        profile = cloud_read.profile_for(self.main, entry)
        reader = partial(cloud_read.preview, self.main, profile) if profile is not None else None
        remote = not entry.member and (profile is not None or remote_location(entry.path))
        remote_image = kind == 'image' and remote
        if remote_image and reader is None and (server_profile := cloud_read.server_image_profile(self.main, entry)) is not None:
            reader = partial(cloud_read.server_image, self.main, server_profile)
        remote_playback = kind in ('video', 'audio') and remote
        self.download_progress.setVisible(remote)
        self.cancel_download.setVisible(remote)
        self.cancel_download.setEnabled(True)
        self.download_progress.setRange(0, 0)
        self.retry.hide()
        from .cloud_trash import preview_trash_key
        trash_key = preview_trash_key(self.main, entry)
        self.delete_button.setText(self.main.tr_key(trash_key))
        self.delete_button.setEnabled(False)
        self.delete_button.setToolTip('')
        self.file_proof = None
        self.reset_playback()
        cache = tempfile.TemporaryDirectory(prefix='opencommander-media-', ignore_cleanup_errors=True) if remote_playback or entry.member else None
        started = time.monotonic()
        def report(count, total):
            elapsed = max(0.1, time.monotonic() - started)
            size = f'{count / 1024**2:.1f} / {total / 1024**2:.1f}' if total > 0 else f'{count / 1024**2:.1f}'
            label = f'{size} MiB · {human_duration(elapsed, self.main.language)} · {count / elapsed / 1024**2:.1f} MiB/s'
            task.signals.progress.emit(min(99, count * 100 // total) if total > 0 else -1, label)
        self.current_image = QImage()
        self.image_label.clear()
        self.stack.setCurrentWidget(self.image_label)
        self.message.setText(self.main.tr_key('media_prepare_playback' if remote_playback else 'loading'))
        self.setWindowTitle(entry.name)
        self.caption.setText(f'{self.index + 1} / {len(self.entries)}  ·  {entry.name}')
        self.previous.setEnabled(self.index > 0)
        self.next.setEnabled(self.index + 1 < len(self.entries))
        self.play.setEnabled(False)
        self.seek.setEnabled(False)
        for control in (self.play, self.seek, self.playback_clock, self.mute, self.volume):
            control.setVisible(kind in ('video', 'audio'))
        self.playback_clock.setText('0:00 / 0:00')
        self.seek.setRange(0, 0)
        def work():
            if cancel.is_set():
                return None
            if entry.cloud_stamp and profile is None:
                raise SafetyError(cloud_trash.CHANGED)
            listed_file = not entry.member and profile is None and entry.file_stamp is not None
            check_proof = not entry.member and (trash_key == 'trash' or listed_file)
            proof = preview_source_stamp(entry.path, cancel, remote=remote) if check_proof else None
            if listed_file and tuple(proof or ()) != entry.file_stamp:
                raise MediaVersionChanged()
            if remote_image:
                if reader is not None:
                    image = online_image(entry, QSize(2560, 1600), cancel, report, reader=reader)
                else:
                    image = online_image(entry, QSize(2560, 1600), cancel, report)
                return entry.path, image, proof
            if remote_playback:
                path = (reader or download_online)(entry, Path(cache.name) / ('preview' + entry.path.suffix), cancel, report)
                return path, None, proof
            path = self.main.materialize(entry, cache=Path(cache.name) if cache else None, cancel=cancel)
            try:
                if kind == 'image':
                    expected = proof if proof and proof[2] == stat.S_IFREG else None
                    image = read_image(path, QSize(2560, 1600), expected=expected)
                else:
                    if not stat.S_ISREG(os.stat(native_path(path)).st_mode):
                        raise ValueError('Media playback requires a regular file')
                    image = None
            finally:
                if proof is not None and preview_source_stamp(entry.path, cancel, remote=False) != proof:
                    raise MediaVersionChanged() from None
            return path, image, proof if trash_key == 'trash' else None
        task = Task(work)
        def downloading(percent, label):
            if not self.closed and generation == self.generation and not cancel.is_set():
                self.download_progress.setRange(0, 100 if percent >= 0 else 0)
                if percent >= 0:
                    self.download_progress.setValue(percent)
                self.message.setText(f'{self.main.tr_key("media_downloading")} · {label}')
        task.signals.progress.connect(downloading, Qt.QueuedConnection)
        self.main.tasks.add(task)
        def done(value, error):
            self.main.tasks.discard(task)
            if cache and (self.closed or generation != self.generation or cancel.is_set() or error or value is None):
                cache.cleanup()
            if self.closed or generation != self.generation:
                return
            self.download_progress.hide()
            self.cancel_download.hide()
            if cancel.is_set():
                self.message.setText(self.main.tr_key('media_download_cancelled'))
                self.retry.show()
                return
            if isinstance(error, MediaVersionChanged):
                self.message.setText(self.main.tr_key('preview_file_changed'))
                return
            message = str(error) if error else warning
            if message == cloud_trash.CHANGED:
                message = self.main.tr_key('preview_cloud_changed')
            self.message.setText(message)
            if error or value is None:
                self.retry.show()
                return
            path, image, self.file_proof = value
            can_delete = not entry.member and bool(self.file_proof or entry.cloud_stamp)
            self.delete_button.setEnabled(can_delete)
            if not can_delete and not entry.member:
                self.delete_button.setToolTip(self.main.tr_key('preview_remove_unverified'))
            self.media_cache = cache
            if kind == 'image':
                self.current_image = image
                self.fit_image()
            else:
                self.stack.setCurrentWidget(self.video if kind == 'video' else self.image_label)
                if kind == 'audio':
                    self.image_label.setText('♫')
                self.play.setEnabled(True)
                self.seek.setEnabled(True)
                self.cache_in_player = cache is not None
                self.set_playback_source(QUrl.fromLocalFile(str(path)))
                QMetaObject.invokeMethod(self.player, 'play', Qt.QueuedConnection)
        task.signals.result.connect(done, Qt.QueuedConnection)
        self.main.pool.start(task)

    def trash_current(self):
        if self.closed or self.deleting or self.main.closing or (self.main.busy and not self.main.operation_running):
            return
        entry = self.entries[self.index]
        if entry.member:
            self.message.setText(self.main.tr_key('zip_readonly'))
            return
        if not self.delete_button.isEnabled():
            return
        if not self.main.confirm_removal([entry], self):
            return
        self.deleting = True
        self.load_cancel.set()
        self.generation += 1
        self.reset_playback()
        self.delete_button.setEnabled(False)
        self.play.setEnabled(False)
        self.seek.setEnabled(False)
        self.retry.hide()
        self.previous.setEnabled(False)
        self.next.setEnabled(False)
        def finished(value, error):
            self.deleting = False
            if self.closed:
                return
            if isinstance(error, PreviewSelectionChanged):
                self.file_proof = None
                self.message.setText(str(error))
                self.previous.setEnabled(self.index > 0)
                self.next.setEnabled(self.index + 1 < len(self.entries))
                return
            if error:
                self.load(warning=str(error))
                return
            self.entries = [item for item in self.entries if item.path != entry.path]
            if not self.entries:
                self.close()
                return
            self.index = min(self.index, len(self.entries) - 1)
            self.load()
        expected = {Path(os.path.abspath(entry.path)): self.file_proof} if self.file_proof else None
        self.main.run_trash([entry], finished, expected=expected)

    def fit_image(self):
        if not self.current_image.isNull():
            self.image_label.setPixmap(QPixmap.fromImage(self.current_image).scaled(
                self.stack.size(), Qt.KeepAspectRatio, Qt.SmoothTransformation))

    def resizeEvent(self, event):
        super().resizeEvent(event)
        self.fit_image()

    def toggle_play(self):
        if not self.play.isEnabled():
            return
        if self.player.playbackState() == QMediaPlayer.PlayingState:
            QMetaObject.invokeMethod(self.player, 'pause', Qt.QueuedConnection)
        else:
            if self.player.mediaStatus() == QMediaPlayer.EndOfMedia:
                self.seek_to(0)
            QMetaObject.invokeMethod(self.player, 'play', Qt.QueuedConnection)

    def seek_to(self, position):
        QMetaObject.invokeMethod(self.player, 'setPosition', Qt.QueuedConnection, Q_ARG('qint64', position))

    def set_playback_source(self, url):
        # Backend audio callbacks may enter Python. Queued calls let Qt perform
        # the transition without holding Python's GIL while waiting for them.
        QMetaObject.invokeMethod(self.player, 'setSource', Qt.QueuedConnection, Q_ARG(QUrl, url))

    def update_playback_button(self, state):
        playing = state == QMediaPlayer.PlayingState
        self.play.setText('Ⅱ' if playing else '▶')
        name = self.main.tr_key('pause' if playing else 'media_play')
        self.play.setAccessibleName(name)
        self.play.setToolTip(name)

    def update_playback_range(self, duration):
        self.seek.setRange(0, min(duration, 2147483647))
        self.update_playback_position(self.player.position())

    def update_playback_position(self, position):
        if not self.seek.isSliderDown():
            self.seek.setValue(position)
        self.playback_clock.setText(f'{playback_time(position)} / {playback_time(self.player.duration())}')

    def playback_failed(self, _, message):
        if not self.closed and not self.player.source().isEmpty():
            self.message.setText(message)
            self.play.setEnabled(False)
            self.seek.setEnabled(False)
            self.retry.show()

    def load_cancelled(self):
        self.load_cancel.set()
        self.cancel_download.setEnabled(False)
        self.message.setText(self.main.tr_key('media_cancelling_download'))

    def reset_playback(self):
        self.set_playback_source(QUrl())
        self.seek.setSliderDown(False)
        self.seek.setRange(0, 0)
        self.playback_clock.setText(f'{playback_time(0)} / {playback_time(0)}')
        if self.media_cache is not None:
            if self.cache_in_player:
                self.retired_caches.append(self.media_cache)
            else:
                self.media_cache.cleanup()
            self.media_cache = None
        self.cache_in_player = False

    def release_playback_caches(self, source):
        if not source.isEmpty() or not self.retired_caches:
            return
        caches, self.retired_caches = self.retired_caches, []

        def cleanup():
            for cache in caches:
                cache.cleanup()

        QTimer.singleShot(0, cleanup)

    def shutdown(self):
        if self.closed:
            return
        self.closed = True
        self.load_cancel.set()
        self.generation += 1
        self.reset_playback()

    def closeEvent(self, event):
        self.shutdown()
        super().closeEvent(event)

    def reject(self):
        self.shutdown()
        super().reject()
