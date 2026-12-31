import argparse
import os
from pathlib import Path
import sys
import tempfile
import time
import json

from PySide6.QtCore import QLockFile, QTimer, Qt
from PySide6.QtWidgets import QApplication
from .ui import MainWindow
from . import __version__
from .provider_process import initialize as initialize_provider_processes
from .platform_support import PLATFORM_NAME, data_directory
from .desktop import ask_default, claim_instance, folder_argument, socket_name, listen
from .x11_drop import install_x11_drop_filter


def claim_profile(state, lock, name, folder, *, interactive):
    """Keep the same startup request while the user frees profile storage."""
    from PySide6.QtCore import QSettings
    from PySide6.QtWidgets import QMessageBox
    from .i18n import interface_language, text

    while True:
        try:
            state.mkdir(parents=True, exist_ok=True, mode=0o700)
        except OSError:
            pass
        else:
            result = claim_instance(lock, name, folder)
            # A running instance might already have received the folder.
            # Do not retry forwarding or remove another process's lock.
            if result != 'failed' or lock.error() == QLockFile.LockFailedError:
                return result
        if not interactive:
            return 'failed'
        settings = QSettings(str(state / 'settings.ini'), QSettings.IniFormat)
        language = interface_language(settings.value('language', '', type=str))
        box = QMessageBox(QMessageBox.Warning, 'OpenCommander', text(language, 'profile_write_failed'))
        box.setTextFormat(Qt.PlainText)
        box.setInformativeText(str(state))
        retry = box.addButton(text(language, 'retry_transfer_storage'), QMessageBox.AcceptRole)
        box.addButton(text(language, 'cancel'), QMessageBox.RejectRole)
        box.setDefaultButton(retry)
        box.exec()
        if box.clickedButton() is not retry:
            return 'failed'


def main():
    parser = argparse.ArgumentParser(description='OpenCommander for ' + PLATFORM_NAME)
    parser.add_argument('folder', nargs='?', help='Folder path or file:// URL to open')
    parser.add_argument('--version', action='version', version='OpenCommander ' + PLATFORM_NAME + ' ' + __version__)
    parser.add_argument('--left', type=Path)
    parser.add_argument('--right', type=Path)
    parser.add_argument('--state-dir', type=Path)
    parser.add_argument('--screenshot', type=Path)
    parser.add_argument('--smoke-test', action='store_true')
    parser.add_argument('--smoke-webp', action='store_true', help=argparse.SUPPRESS)
    media_smoke = parser.add_mutually_exclusive_group()
    media_smoke.add_argument('--smoke-audio', type=Path, help=argparse.SUPPRESS)
    media_smoke.add_argument('--smoke-video', type=Path, help=argparse.SUPPRESS)
    parser.add_argument('--smoke-report', type=Path, help=argparse.SUPPRESS)
    args = parser.parse_args()
    args.smoke_test = args.smoke_test or args.smoke_webp
    smoke_media = args.smoke_audio or args.smoke_video
    if args.smoke_test and smoke_media:
        parser.error('Media playback checks require a separate run')
    if args.folder:
        try:
            args.left = folder_argument(args.folder)
        except ValueError as error:
            parser.error(str(error))
    fixture = tempfile.TemporaryDirectory(prefix='opencommander-smoke-') if args.smoke_test or smoke_media else None
    if fixture:
        root = Path(fixture.name)
        args.state_dir = args.state_dir or root / 'state'
        args.left = args.left or root / 'left'
        args.right = args.right or root / 'right'
        for directory in (args.left, args.right):
            directory.mkdir(parents=True, exist_ok=True)
    state = args.state_dir or data_directory()
    if os.environ.get("WAYLAND_DISPLAY"):
        os.environ.setdefault("QT_QPA_PLATFORM", "wayland;xcb")
    app = QApplication(sys.argv[:1])
    app.setDesktopFileName("opencommander")
    app.setApplicationName('OpenCommander')
    app.setOrganizationName('OpenCommander')
    app.setStyle('Fusion')
    lock = QLockFile(str(state / 'session.lock'))
    name = socket_name(state)
    instance = claim_profile(state, lock, name, args.left,
                             interactive=sys.platform == 'linux' and not (fixture or args.screenshot))
    if instance == 'forwarded':
        return 0
    if instance != 'primary':
        print('OpenCommander could not open this profile or contact its window.', file=sys.stderr)
        return 1
    initialize_provider_processes()
    window = MainWindow(state, args.left, args.right)
    if sys.platform == 'linux' and not fixture:
        from . import cloud_vault
        from .ui import Task
        window.use_cloud_keyring = True
        # Backend sessions can rotate credentials during any provider operation.
        # Only changed, valid profiles are written to Secret Service.
        def sync_sessions():
            if window.closing or getattr(window, 'syncing_cloud_keys', False):
                return
            profiles = window.cloud_session_profiles()
            if not profiles:
                return
            window.syncing_cloud_keys = True
            task = Task(lambda: cloud_vault.flush(state, profiles))
            def done(_, error):
                window.syncing_cloud_keys = False
                if error and not window.closing:
                    window.status.setText(cloud_vault.UNAVAILABLE)
            task.signals.result.connect(done, Qt.QueuedConnection)
            window.start_background(task)
        timer = QTimer(window)
        timer.timeout.connect(sync_sessions)
        timer.start(5000)
    server = listen(window, name)
    window.show()
    drop_filter = install_x11_drop_filter(app, window)
    if not (args.smoke_test or smoke_media or args.screenshot):
        QTimer.singleShot(500, lambda: ask_default(window))
    exit_status = [0]
    if smoke_media:
        from PySide6.QtMultimedia import QMediaPlayer
        from .filesystem import Entry

        filename = smoke_media.resolve(strict=True)
        entry = Entry(filename.name, filename, False, filename.stat().st_size)
        window.open_entry(entry)
        preview = window.preview_dialog
        player = preview.player
        position = [0]
        video = dict(decoded=False, thumbnail=False, clicked=False, positioned=False)

        if args.smoke_video:
            from .media import ThumbnailCache, thumbnail
            from PySide6.QtCore import QPoint, Qt
            from PySide6.QtTest import QTest
            if ThumbnailCache.eligible(entry, window.active) == 'video':
                video['thumbnail'] = not thumbnail(filename, 'video').isNull()

            def decoded(frame):
                if not frame.isValid():
                    return
                video['decoded'] = True
                if player.duration() > 0 and not video['clicked']:
                    video['clicked'] = True
                    QTest.mouseClick(preview.seek, Qt.LeftButton,
                                     pos=QPoint(preview.seek.width() // 2, preview.seek.height() // 2))

            preview.video.videoSink().videoFrameChanged.connect(decoded)

        def record_position(value):
            position[0] = max(value, position[0])
            if args.smoke_video and video['clicked'] and abs(value - player.duration()/2) <= 100:
                video['positioned'] = True

        def finish_audio(error=None):
            exposed = bool(window.windowHandle() and window.windowHandle().isExposed())
            device = not preview.audio.device().isNull()
            playback_checked = all(video.values()) if args.smoke_video else device
            ok = not error and exposed and playback_checked and position[0] > 0
            report = dict(ok=bool(ok), window_exposed=exposed, audio_device=device,
                          playback_ms=position[0], error=error)
            if args.smoke_video:
                report['video'] = video
            if args.smoke_report:
                args.smoke_report.write_text(json.dumps(report), encoding='utf-8')
            print(json.dumps(report), flush=True)
            exit_status[0] = int(not ok)
            window.close()
            app.quit()

        player.positionChanged.connect(record_position)
        player.errorOccurred.connect(lambda _, message: finish_audio(message or 'playback failed'))
        player.mediaStatusChanged.connect(
            lambda status: finish_audio() if status == QMediaPlayer.EndOfMedia else None)
        audio_deadline = QTimer(window)
        audio_deadline.setSingleShot(True)
        audio_deadline.timeout.connect(lambda: finish_audio('playback timed out'))
        audio_deadline.start(12000)
    if args.smoke_test:
        import libarchive
        from .archives import open_archive
        from .commander_tools import digest
        from .i18n import language_choices
        from .operations import checked_members
        from .operations import FileEngine, Cancelled
        from PySide6.QtCore import QUrl
        from PySide6.QtGui import QTextDocument
        from PySide6.QtPrintSupport import QPrinter
        original_language = window.language_preference
        window.change_language('fr')
        smoke_localization = len(language_choices()) == 20 and window.actions['copy'].text() == 'Copier'
        window.change_language(original_language)
        window.help()
        help_dialog = window.help_dialog
        help_dialog.open_chapter('cloud')
        help_dialog.query.setText('OneDrive')
        handbook = help_dialog.handbook
        handbook_image = handbook.path and handbook.document().resource(
            QTextDocument.ImageResource, QUrl.fromLocalFile(str(handbook.path.parent / 'assets/opencommander.png')))
        printed_handbook = Path(fixture.name) / 'handbook.pdf'
        printer = QPrinter()
        printer.setOutputFormat(QPrinter.PdfFormat)
        printer.setOutputFileName(str(printed_handbook))
        handbook.document().print_(printer)
        smoke_handbook = bool(handbook_image and help_dialog.matches and
                              printed_handbook.is_file() and printed_handbook.read_bytes().startswith(b'%PDF-'))
        help_dialog.close()
        copy_root = Path(fixture.name)
        copy_source = copy_root / 'resume.bin'
        copy_source.write_bytes(b'a' * 2 * 1024**2)
        copy_target = copy_root / 'resume-target'
        copy_target.mkdir()
        copy_engine = FileEngine(copy_root / 'resume-state')
        copy_job = copy_engine.transfers.create([copy_source], copy_target, 'keep')
        def pause_copy(*_):
            copy_engine.pause.set()
            copy_engine.cancel.set()
        copy_engine.progress = pause_copy
        try:
            copy_engine.transfer([copy_source], copy_target, job_id=copy_job['id'])
        except Cancelled:
            pass
        else:
            raise AssertionError('Copy did not pause')
        copy_engine = FileEngine(copy_engine.state_dir)
        copy_engine.transfer([copy_source], copy_target, job_id=copy_job['id'])
        assert (copy_target / copy_source.name).read_bytes() == copy_source.read_bytes()
        assert not copy_engine.transfers.jobs()
        for kind, compression, suffix in (('ustar', 'gzip', '.tgz'), ('7zip', None, '.7z')):
            archive_path = Path(fixture.name) / ('archive-smoke' + suffix)
            with libarchive.file_writer(str(archive_path), kind, compression) as writer:
                writer.add_file_from_memory('hello.txt', 5, b'hello')
            with open_archive(archive_path) as archive:
                member = checked_members(archive)[0]
                with archive.open(member) as stream:
                    assert stream.read() == b'hello'
        from PySide6.QtGui import QImage, QColor
        from .filesystem import Entry
        sample = QImage(120, 80, QImage.Format_RGB32)
        sample.fill(QColor('#408acb'))
        sample_path = Path(fixture.name) / 'preview.JPG'
        if args.smoke_webp:
            sample_path = sample_path.with_suffix('.webp')
            # A lossless 16×12 image with a red left half and a blue right half.
            # The fixture is independent of the installed WebP encoder.
            sample_path.write_bytes(bytes.fromhex(
                '524946462a000000574542505650384c1d0000002f0fc002000f701ea76b999f'
                'e474fe430b62c164fed2bd2144f43f740100'))
        else:
            sample.save(str(sample_path))
        entry = Entry(sample_path.name, sample_path, False, sample_path.stat().st_size)
        from PySide6.QtWidgets import QMenu
        from types import SimpleNamespace
        from .cloud_actions import add_cloud_actions
        window.external_cloud_profiles = [dict(id='external_smoke', kind='drive', name='Google Drive smoke',
            external=True, mount_root=str(sample_path.parent), remote_base='smoke:', config_path=str(sample_path.parent / 'unused.conf'))]
        share_entry = Entry(sample_path.name, sample_path, False, entry.size,
                            cloud_stamp=('fixture-config', 'fixture-object', False, entry.size, '', {}, ''))
        cloud_menu = QMenu(window)
        add_cloud_actions(cloud_menu, SimpleNamespace(main=window, archive=None, selected=lambda: [share_entry]))
        assert cloud_menu.actions()[-1].menu().actions()[0].isEnabled()
        window.external_cloud_profiles = []
        window.open_entry(entry)
        from .media import online_image
        from .ui import Task
        from PySide6.QtCore import QSize
        import threading
        from .desktop import read_only_helper
        folder_query = {'path': str(copy_target), 'action': 'folder-identity'}
        folder_query['identity'] = read_only_helper('path_probe', folder_query, threading.Event(), timeout=4)
        folder_query['action'] = 'folder-size'
        measured = read_only_helper('path_probe', folder_query, threading.Event(), timeout=10)
        assert measured['complete'] and measured['bytes'] == copy_source.stat().st_size
        smoke_download = [False]
        task = Task(lambda: online_image(entry, QSize(96, 64), threading.Event()))
        task.signals.result.connect(lambda value, error: smoke_download.__setitem__(0, not error and not value.isNull()))
        window.start_background(task)
        # Exercise the actual view action, durable queue, worker completion,
        # refresh and 100% card, not only FileEngine in a separate fixture.
        gui_source, gui_target = copy_root / 'gui-source', copy_root / 'gui-target'
        gui_source.mkdir(); gui_target.mkdir()
        project = gui_source / 'GUI-Kopiertest'
        project.mkdir()
        (project / 'data.bin').write_bytes(b'g' * 2 * 1024**2)
        (project / 'Grüße.txt').write_text('GUI copy fixture')
        preview_query = dict(action='text-preview', path=str(project / 'Grüße.txt'))
        preview = read_only_helper('path_probe', preview_query, threading.Event(), timeout=10)
        assert preview['state'] == 'text' and preview['content'] == 'GUI copy fixture' and preview['proof']
        from .drawing_compare import read_page
        from .drawing_dialog import write_report

        drawing_files = [gui_source / 'compare.svg', gui_target / 'compare.dxf']
        drawing_files[0].write_text('<svg xmlns="http://www.w3.org/2000/svg" width="200" height="160">'
                                    '<rect width="80" height="80"/></svg>', encoding='utf-8')
        drawing_files[1].write_text('0\nSECTION\n2\nENTITIES\n0\nCIRCLE\n10\n20\n20\n25\n40\n10\n0\nENDSEC\n0\nEOF\n',
                                    encoding='ascii')
        drawing_report = copy_root / 'drawing-report.pdf'
        smoke_drawing = {'done': False, 'error': None}

        def start_drawing():
            for pane, filename in zip(window.panes, drawing_files):
                if not any(entry.path == filename for entry in pane.model.entries):
                    if time.monotonic() < smoke_deadline:
                        QTimer.singleShot(20, start_drawing)
                    return
                row = next(i for i, entry in enumerate(pane.model.entries) if entry.path == filename)
                pane.table.selectRow(pane.proxy.mapFromSource(pane.model.index(row, 0)).row())
            window.actions['drawing_title'].trigger()
            check_drawing()

        def check_drawing():
            dialog = window.drawing_dialog
            try:
                if dialog.result is None:
                    if time.monotonic() < smoke_deadline:
                        QTimer.singleShot(20, check_drawing)
                    return
                assert dialog.isVisible() and dialog.windowHandle().isExposed()
                assert dialog.paths == drawing_files and dialog.result.regions
                dialog.mode.setCurrentIndex(1)
                dialog.slider.setValue(73)
                dialog.mode.setCurrentIndex(2)
                dialog.zoom(1.25)
                dialog.fit_view()
                dialog.go_region(1)
                write_report(drawing_report, dialog.result, dialog.windowTitle(), 1,
                             [path.name for path in drawing_files], dialog.status.text())
                assert not read_page(drawing_report, 0, 400).image.isNull()
                if args.screenshot:
                    args.screenshot.parent.mkdir(parents=True, exist_ok=True)
                    assert dialog.grab().save(str(args.screenshot.with_name(args.screenshot.stem + '-drawcompare.png')))
                smoke_drawing['done'] = True
                dialog.close()
                start_gui_copy()
            except Exception as error:
                smoke_drawing['error'] = str(error) or type(error).__name__
                dialog.close()
                start_gui_copy()
        zip_path = copy_engine.make_zip([project / 'Grüße.txt'], copy_root / 'test.zip')
        with open_archive(zip_path) as archive:
            member = checked_members(archive)[0]
            with archive.open(member) as stream:
                assert member.filename == 'Grüße.txt' and stream.read() == b'GUI copy fixture'
        window.panes[0].path_edit.setText(gui_source.as_uri())
        window.panes[0].navigate_text()
        window.panes[1].navigate(gui_target)
        smoke_copy = dict(done=False, error=None, deadline=time.monotonic()+20)
        def copied(value):
            try:
                if value:
                    raise RuntimeError(str(value))
                assert (gui_target / project.name / 'data.bin').read_bytes() == (project / 'data.bin').read_bytes()
                assert (gui_target / project.name / 'Grüße.txt').read_text() == 'GUI copy fixture'
                copied_file = gui_target / project.name / 'Grüße.txt'
                renamed_file = copied_file.with_name('Renamed.txt')
                window.engine.rename(copied_file, renamed_file.name)
                assert renamed_file.is_file() and not copied_file.exists()
                assert digest(renamed_file, threading.Event()) == digest(project / 'Grüße.txt', threading.Event())
                card = next(iter(window.transfers.cards.values()))
                assert card.state == 'complete' and card.progress.value() == 100
                assert not window.engine.transfers.jobs()
            except Exception as error:
                smoke_copy['error'] = str(error) or type(error).__name__
            smoke_copy['done'] = True
        window.operation_finished.connect(copied)
        def start_gui_copy():
            if time.monotonic() >= smoke_copy['deadline']:
                smoke_copy.update(done=True, error='GUI listing timeout')
                return
            pane = window.panes[0]
            if not any(entry.path == project for entry in pane.model.entries):
                QTimer.singleShot(20, start_gui_copy)
                return
            row = next(i for i, entry in enumerate(pane.model.entries) if entry.path == project)
            pane.table.selectRow(pane.proxy.mapFromSource(pane.model.index(row, 0)).row())
            window.activate(pane)
            window.actions['copy'].trigger()
        QTimer.singleShot(0, start_drawing)
    if args.screenshot or args.smoke_test:
        smoke_deadline = time.monotonic() + 20
        def finish():
            if args.smoke_test and (not smoke_copy['done'] or not smoke_download[0]) and time.monotonic() < smoke_deadline:
                QTimer.singleShot(100, finish)
                return
            if args.screenshot:
                args.screenshot.parent.mkdir(parents=True, exist_ok=True)
                if not window.grab().save(str(args.screenshot)):
                    exit_status[0] = 1
            if args.smoke_test:
                preview = window.preview_dialog
                image = preview.current_image
                smoke_webp = (args.smoke_webp and image.size() == QSize(16, 12)
                              and image.pixelColor(2, 5) == QColor('#e63c24')
                              and image.pixelColor(12, 5) == QColor('#408acb')
                              and preview.isVisible() and not preview.image_label.pixmap().isNull())
                if not smoke_copy['done'] or smoke_copy['error']:
                    exit_status[0] = 1
                    print('FAIL: GUI copy/queue completion:', smoke_copy['error'] or 'timeout')
                elif not smoke_localization:
                    exit_status[0] = 1
                    print('FAIL: desktop language catalog could not be used')
                elif not smoke_drawing['done']:
                    exit_status[0] = 1
                    print('FAIL: DrawCompare, CAD rendering and PDF report:', smoke_drawing['error'] or 'timeout')
                elif not smoke_handbook:
                    exit_status[0] = 1
                    print('FAIL: packaged offline handbook and images could not be searched')
                elif image.isNull() or not smoke_download[0]:
                    exit_status[0] = 1
                    print('FAIL: media preview did not load')
                elif args.smoke_webp and not smoke_webp:
                    exit_status[0] = 1
                    print('FAIL: WebP preview did not display the expected image')
                else:
                    image_format = 'WebP' if args.smoke_webp else 'JPEG'
                    print('PASS: ' + PLATFORM_NAME + ' desktop, GUI Copy action/queue/100% completion, rename and SHA-256 comparison, ' + image_format + ' viewer, online-image download, ZIP/TAR/7z, external Drive menu, DrawCompare/PDF report, persisted copy pause/resume and offline handbook')
                if args.smoke_report:
                    handle = window.windowHandle()
                    args.smoke_report.write_text(json.dumps(dict(ok=exit_status[0] == 0, platform=PLATFORM_NAME,
                        qt_platform=app.platformName(), window_exposed=handle is not None and handle.isExposed(),
                        offline_handbook=smoke_handbook, drawcompare=smoke_drawing['done'],
                        image=not image.isNull(), webp_preview=smoke_webp, download=smoke_download[0],
                        gui_copy=smoke_copy['done'] and not smoke_copy['error'], localization=smoke_localization)), encoding='utf-8')
                window.close()
        QTimer.singleShot(2000, finish)
    result = app.exec()
    # A desktop session may quit the event loop without closing the window.
    if getattr(window, 'use_cloud_keyring', False) and not getattr(window, 'cloud_exit_handled', False):
        try:
            cloud_vault.flush(state, window.cloud_session_profiles())
        except OSError:
            print(cloud_vault.UNAVAILABLE, file=sys.stderr)
    if drop_filter is not None:
        app.removeNativeEventFilter(drop_filter)
    server.close()
    lock.unlock()
    if fixture:
        fixture.cleanup()
    return result or exit_status[0]


if __name__ == '__main__':
    raise SystemExit(main())
