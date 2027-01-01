import argparse
import os
import shutil
from pathlib import Path
import sys
import tempfile
import time
import json

from PySide6.QtCore import QLocale, QLockFile, QSettings, QTimer
from PySide6.QtWidgets import QApplication, QMessageBox
from .ui import MainWindow
from . import __version__
from .platform_support import PLATFORM_NAME, data_directory
from .desktop import ask_default, folder_argument, socket_name, forward, listen


def main():
    parser = argparse.ArgumentParser(description='OpenCommander for ' + PLATFORM_NAME)
    parser.add_argument('folder', nargs='?', help='Folder path or file:// URL to open')
    parser.add_argument('--version', action='version', version='OpenCommander ' + PLATFORM_NAME + ' ' + __version__)
    parser.add_argument('--left', type=Path)
    parser.add_argument('--right', type=Path)
    parser.add_argument('--state-dir', type=Path)
    parser.add_argument('--screenshot', type=Path)
    parser.add_argument('--screenshot-view', choices=('main', 'search', 'search-results', 'icloud', 'connections',
                                                     'locations', 'history', 'transfers', 'help', 'drawing'),
                        default='main', help=argparse.SUPPRESS)
    parser.add_argument('--screenshot-compact', action='store_true', help=argparse.SUPPRESS)
    parser.add_argument('--smoke-test', action='store_true')
    parser.add_argument('--smoke-report', type=Path, help=argparse.SUPPRESS)
    args = parser.parse_args()
    if args.folder:
        try:
            args.left = folder_argument(args.folder)
        except ValueError as error:
            parser.error(str(error))
    if args.smoke_test and os.name == 'nt':
        import ssl

        try:
            ssl.create_default_context()
        except OSError as error:
            raise RuntimeError('Windows HTTPS runtime could not initialize TLS.') from error
    fixture = tempfile.TemporaryDirectory(prefix='opencommander-smoke-') if args.smoke_test else None
    if fixture:
        root = Path(fixture.name)
        args.state_dir = args.state_dir or root / 'state'
        args.left = args.left or root / 'left'
        args.right = args.right or root / 'right'
        for directory in (args.left, args.right):
            directory.mkdir(parents=True, exist_ok=True)
    state = args.state_dir or data_directory()
    state.mkdir(parents=True, exist_ok=True, mode=0o700)
    if os.environ.get("WAYLAND_DISPLAY"):
        os.environ.setdefault("QT_QPA_PLATFORM", "wayland;xcb")
    app = QApplication(sys.argv[:1])
    app.setDesktopFileName("opencommander")
    app.setApplicationName('OpenCommander')
    app.setOrganizationName('OpenCommander')
    app.setStyle('Fusion')
    lock = QLockFile(str(state / 'session.lock'))
    while True:
        try:
            profile_full = shutil.disk_usage(state).free == 0
        except OSError:
            profile_full = False
        # Qt can leave an empty lock open when it cannot write the owner data.
        if not profile_full and lock.tryLock(0):
            break
        if forward(socket_name(state), args.left):
            return 0
        if profile_full:
            profile_in_use = lock.getLockInfo()[0]
        else:
            profile_in_use = lock.error() == QLockFile.LockError.LockFailedError
        if profile_in_use:
            print('OpenCommander is already using this profile. Please close the older version and restart.', file=sys.stderr)
            return 1
        settings = QSettings(str(state / 'settings.ini'), QSettings.IniFormat)
        default_language = 'de' if QLocale.system().name().startswith('de') else 'en'
        de = settings.value('language', default_language) == 'de'
        if profile_full:
            message = ('Auf dem Laufwerk des OpenCommander-Profils ist kein Speicherplatz frei. '
                       'Gib Speicherplatz frei und wähle „Erneut versuchen“.' if de else
                       'The drive containing the OpenCommander profile is full. Free some space, then choose Retry.')
            if args.smoke_test or args.screenshot:
                print(message, file=sys.stderr)
                return 1
            warning = QMessageBox(QMessageBox.Warning, 'OpenCommander', message,
                                  QMessageBox.Retry | QMessageBox.Cancel)
            if de:
                warning.button(QMessageBox.Retry).setText('Erneut versuchen')
                warning.button(QMessageBox.Cancel).setText('Abbrechen')
            warning.setDefaultButton(QMessageBox.Cancel)
            if warning.exec() == QMessageBox.Retry:
                continue
        else:
            message = ('OpenCommander konnte das Profil nicht sperren. Prüfe den Zugriff auf den Profilordner.' if de else
                       'OpenCommander could not lock the profile. Check access to the profile directory.')
            if args.smoke_test or args.screenshot:
                print(message, file=sys.stderr)
            else:
                QMessageBox.critical(None, 'OpenCommander', message)
        return 1
    if os.name == 'nt':
        from .windows_native import protect_profile_metadata
        try:
            protect_profile_metadata(state)
        except OSError as error:
            message = f'Windows-Profil konnte nicht geschützt werden / Could not secure the Windows profile.\n{error}'
            if args.smoke_test or args.screenshot:
                print(message, file=sys.stderr)
            else:
                QMessageBox.critical(None, 'OpenCommander', message)
            return 1
    drawings = None
    if args.screenshot and args.screenshot_view == 'drawing' and args.left and args.right:
        drawings = [args.left.absolute(), args.right.absolute()]
        args.left, args.right = (p.parent for p in drawings)
    window = MainWindow(state, args.left, args.right)
    if os.name == 'nt':
        from .file_drag import prune_archive_exports
        from .ui import Task
        window.start_background(Task(lambda: prune_archive_exports(state)))
    if args.screenshot and args.screenshot_compact:
        window.resize(790, 520)
    server = listen(window, socket_name(state))
    window.show()
    if not args.smoke_test and not args.screenshot:
        QTimer.singleShot(500, lambda: ask_default(window))
    exit_status = [0]
    if args.smoke_test:
        import libarchive
        from .archives import open_archive
        from .operations import checked_members
        from .operations import FileEngine, Cancelled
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
        if os.name == 'nt':
            from .file_drag import open_pane_drop
            from .transfer_store import guards_for
            from PySide6.QtCore import Qt

            source_tree = copy_root / 'Tree'
            (source_tree / 'Nested').mkdir(parents=True)
            sample_file = source_tree / 'Nested' / 'sample.txt'
            sample_file.write_bytes(b'OpenCommander Windows folder check')
            guards = guards_for([source_tree, copy_target])
            ntfs = (guards[-1]['mount'] or {}).get('filesystem', '').lower() == 'ntfs'
            tree_job = copy_engine.transfers.create([source_tree], copy_target, 'keep', guards,
                                                    extra_ntfs_checks=True, early_folder_copy=True)
            phases = set()
            copy_engine.metrics_report = lambda event: phases.add(event['phase'])
            copy_engine.transfer([source_tree], copy_target, job_id=tree_job['id'])
            left, right = window.panes
            if ((copy_target / 'Tree/Nested/sample.txt').read_bytes() != sample_file.read_bytes()
                    or (ntfs and 'readback' not in phases)
                    or not open_pane_drop(left, right, Qt.NoModifier)
                    or open_pane_drop(left, right, Qt.ShiftModifier)):
                raise RuntimeError('Windows folder transfer or drag policy failed')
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
        sample.save(str(sample_path))
        entry = Entry(sample_path.name, sample_path, False, sample_path.stat().st_size)
        from PySide6.QtWidgets import QMenu
        from types import SimpleNamespace
        from .cloud_actions import add_cloud_actions
        window.external_cloud_profiles = [dict(id='external_smoke', kind='drive', name='Google Drive smoke',
            external=True, mount_root=str(sample_path.parent), remote_base='smoke:', config_path=str(sample_path.parent / 'unused.conf'))]
        cloud_menu = QMenu(window)
        add_cloud_actions(cloud_menu, SimpleNamespace(main=window, archive=None, selected=lambda: [entry]))
        assert cloud_menu.actions()[-1].menu().actions()[0].isEnabled() == (os.name != 'nt')
        window.external_cloud_profiles = []
        if os.name == 'nt':
            from .online_ui import mount_path
            profile = dict(id='oc_smoke', kind='drive', name='Google Drive smoke')
            window.online_profiles = [profile]
            item = Entry('verified.jpg', mount_path(state, profile['id']) / 'verified.jpg', False,
                         provider_id='verifiedID', provider_version=('verifiedID', False))
            cloud_menu = QMenu(window)
            add_cloud_actions(cloud_menu, SimpleNamespace(main=window, archive=None, selected=lambda: [item]))
            assert cloud_menu.actions()[-1].menu().actions()[0].isEnabled()
            window.online_profiles = []
        window.open_entry(entry)
        from .media import online_image
        from .ui import Task
        from PySide6.QtCore import QSize
        import threading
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
        window.panes[0].navigate(gui_source)
        window.panes[1].navigate(gui_target)
        smoke_copy = dict(done=False, error=None, deadline=time.monotonic()+20)
        def copied(value):
            try:
                if value:
                    raise RuntimeError(str(value))
                assert (gui_target / project.name / 'data.bin').read_bytes() == (project / 'data.bin').read_bytes()
                assert (gui_target / project.name / 'Grüße.txt').read_text() == 'GUI copy fixture'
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
        QTimer.singleShot(0, start_gui_copy)
    if args.screenshot or args.smoke_test:
        smoke_deadline = time.monotonic() + 20

        def exit_after_window_closes():
            if window.isVisible():
                QTimer.singleShot(50, exit_after_window_closes)
            else:
                app.exit(exit_status[0])

        screenshot_widget = None

        def finish():
            nonlocal screenshot_widget
            if args.screenshot and screenshot_widget is None:
                screenshot_widget = window
                view = args.screenshot_view
                if view in ('search', 'search-results'):
                    window.show_tools('search')
                    screenshot_widget = window.tools_dialog
                    if view == 'search-results':
                        screenshot_widget.run_button.click()
                elif view == 'drawing':
                    window.draw_action.trigger()
                    screenshot_widget = window.tools_dialog
                    if drawings:
                        screenshot_widget.paths = drawings
                        screenshot_widget.refresh()
                elif view == 'icloud':
                    window.online_locations(icloud_setup=True)
                    screenshot_widget = window.online_dialog
                    index = screenshot_widget.provider.findData('iclouddrive')
                    screenshot_widget.provider.setCurrentIndex(index)
                elif view == 'connections':
                    window.connections()
                    screenshot_widget = window.connections_dialog
                elif view == 'locations':
                    window.location_settings()
                    screenshot_widget = window.location_settings_dialog
                elif view == 'history':
                    if not window.history_dock.isVisible():
                        window.toggle_history()
                elif view == 'transfers':
                    window.show_transfers()
                elif view == 'help':
                    window.help()
                    screenshot_widget = window.help_dialog
                QTimer.singleShot(250, finish)
                return
            if args.screenshot and (getattr(screenshot_widget, 'pending', False) or getattr(screenshot_widget, 'running', None)) and time.monotonic() < smoke_deadline:
                QTimer.singleShot(100, finish)
                return
            if args.smoke_test and (not smoke_copy['done'] or not smoke_download[0]) and time.monotonic() < smoke_deadline:
                QTimer.singleShot(100, finish)
                return
            if args.screenshot:
                if args.screenshot_view == 'drawing' and drawings and not screenshot_widget.result:
                    exit_status[0] = 1
                args.screenshot.parent.mkdir(parents=True, exist_ok=True)
                if not screenshot_widget.grab().save(str(args.screenshot)):
                    exit_status[0] = 1
            if args.smoke_test:
                if not smoke_copy['done'] or smoke_copy['error']:
                    exit_status[0] = 1
                    print('FAIL: GUI copy/queue completion:', smoke_copy['error'] or 'timeout')
                elif window.preview_dialog.current_image.isNull() or not smoke_download[0]:
                    exit_status[0] = 1
                    print('FAIL: media preview did not load')
                else:
                    print('PASS: ' + PLATFORM_NAME + ' desktop, GUI Copy action/queue/100% completion, JPEG viewer, online-image download, TAR/7z, external Drive menu and persisted copy pause/resume')
                if args.smoke_report:
                    temporary_report = None
                    try:
                        with tempfile.NamedTemporaryFile(mode='w', encoding='utf-8', dir=args.smoke_report.parent,
                                                         prefix='.opencommander-smoke-', delete=False) as report:
                            temporary_report = Path(report.name)
                            json.dump(dict(ok=exit_status[0] == 0, platform=PLATFORM_NAME,
                                image=not window.preview_dialog.current_image.isNull(), download=smoke_download[0],
                                gui_copy=smoke_copy['done'] and not smoke_copy['error'],
                                windows_tls_checked=os.name == 'nt',
                                windows_pane_check=os.name == 'nt',
                                ntfs_readback=os.name == 'nt' and 'readback' in phases), report)
                            report.flush()
                            os.fsync(report.fileno())
                        os.replace(temporary_report, args.smoke_report)
                    except OSError as error:
                        exit_status[0] = 1
                        print(f'FAIL: could not save smoke report: {error}', file=sys.stderr)
                    finally:
                        if temporary_report is not None:
                            try:
                                temporary_report.unlink(missing_ok=True)
                            except OSError as error:
                                exit_status[0] = 1
                                print(f'FAIL: could not clean up smoke report: {error}', file=sys.stderr)
            window.close()
            # A packaged Qt session can keep running after the main window
            # closes. These command-line diagnostics are one-shot operations.
            exit_after_window_closes()
        QTimer.singleShot(2000, finish)
    result = app.exec()
    server.close()
    lock.unlock()
    if fixture:
        fixture.cleanup()
    return result or exit_status[0]


if __name__ == '__main__':
    raise SystemExit(main())
