"""Exercise user installation and directory associations in a private Linux desktop."""

import configparser
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time
import traceback
from contextlib import ExitStack
from functools import partial

import pyatspi

from desktop_acceptance import click, control, expect_path, key, matching, navigate_to, record, visible_file
from desktop_drag import bounds, command, mouse, place, select_thunar_icon, start, until, visible_components, window


PROMPT = r'^Default file manager$'
COMMANDER = r'^OpenCommander · Linux '
OC_DESKTOP_ID = 'opencommander.desktop'
GIO_DEFAULT = ('from gi.repository import Gio; '
               'app = Gio.AppInfo.get_default_for_type("inode/directory", False); '
               'print(app.get_id() if app else "")')


def host_command(*argv, env):
    return subprocess.run(argv, check=True, text=True, capture_output=True, timeout=10, env=env).stdout.strip()


def opencommander_window():
    return until('OpenCommander main window', lambda: window(COMMANDER))


def capture_application(identifier, path):
    if shutil.which('import'):
        command('import', '-window', identifier, str(path))
        return
    import gi
    gi.require_version('Gdk', '3.0')
    gi.require_version('GdkX11', '3.0')
    from gi.repository import Gdk, GdkX11
    app = GdkX11.X11Window.foreign_new_for_display(Gdk.Display.get_default(), int(identifier))
    image = Gdk.pixbuf_get_from_window(app, 0, 0, app.get_width(), app.get_height())
    image.savev(str(path), 'png', [], [])


def application_windows():
    return set(command('xdotool', 'search', '--onlyvisible', '--name', COMMANDER, check=False).splitlines())


def window_process(identifier):
    line = command('xprop', '-id', identifier, '_NET_WM_PID', check=False)
    return line.partition(' = ')[2] or None


def saved_setting(path, key):
    settings = configparser.ConfigParser(interpolation=None)
    settings.read(path, encoding='utf-8')
    return settings.get('General', key, fallback=None)


def press_button(name):
    click(control(name, role=pyatspi.ROLE_PUSH_BUTTON)[1])


def left_table():
    return min(visible_components('opencommander', role=pyatspi.ROLE_TABLE), key=lambda area: area.x)


def widen_left_tree():
    before = left_table().x
    for offset in (7, 8, 6, 9):
        table = left_table()
        x, y = table.x - offset, table.y + table.height // 2
        mouse((x, y))
        command('xdotool', 'mousedown', '1')
        try:
            mouse((x + 68, y))
        finally:
            command('xdotool', 'mouseup', '1')
        time.sleep(0.2)
        wide = left_table().x
        if wide - before >= 40:
            return before, wide
    raise AssertionError('The left file table must move when the tree widens')


def assert_no_new_prompt(identifier):
    # The first-run question is scheduled after the main window becomes visible.
    deadline = time.monotonic() + 1.5
    while time.monotonic() < deadline:
        assert window(COMMANDER) == identifier and not window(PROMPT), 'Unexpected first-start question'
        time.sleep(0.1)


def default_settings():
    key('ctrl+comma')
    until('location settings window', lambda: window(r'^Settings / Locations$'))
    press_button('Default file manager …')
    until('default file manager settings', lambda: window(PROMPT))


def launch_from_appfinder(stack, env, output):
    start(stack, ['xfce4-appfinder'], env, output / 'appfinder.log')
    finder = until('Xfce Application Finder', lambda: window(r'^Application Finder'))
    command('xdotool', 'windowactivate', '--sync', finder)
    # The expanded finder focuses the search field when it opens. The
    # package binary is outside PATH, so Enter must use the menu entry.
    command('xdotool', 'type', '--clearmodifiers', 'OpenCommander')
    time.sleep(0.5)
    key('Return')
    return opencommander_window()


def exercise(program, output, report, scenario):
    with tempfile.TemporaryDirectory(prefix='OpenCommander associations ') as folder, ExitStack() as stack:
        root = Path(folder)
        config, data, cache, state, target = (root / name for name in
                                               ('config', 'data', 'cache', 'state', 'Folder from desktop'))
        for path in (config, data, cache, state, target):
            path.mkdir()
        marker = target / 'File in the correct folder.txt'
        marker.write_bytes(b'desktop dispatch case\n')
        marker_digest = hashlib.sha256(marker.read_bytes()).hexdigest()
        env = dict(os.environ, XDG_CONFIG_HOME=str(config), XDG_DATA_HOME=str(data), XDG_CACHE_HOME=str(cache),
                   XDG_STATE_HOME=str(state), XDG_CURRENT_DESKTOP='XFCE', DESKTOP_SESSION='xfce',
                   QT_QPA_PLATFORM='xcb', QT_LINUX_ACCESSIBILITY_ALWAYS_ON='1', LANG='C.UTF-8')
        host = partial(host_command, env=env)
        settings = data / 'opencommander' / 'settings.ini'

        def native_default():
            return host('/usr/bin/python3', '-c', GIO_DEFAULT)

        def set_native_default(identifier):
            host('xdg-mime', 'default', identifier, 'inode/directory')
            until(f'{identifier} is the GIO folder handler', lambda: native_default() == identifier)

        app_dir = Path('/usr/share/applications')
        previous = next((path.name for path in app_dir.iterdir() if path.name.casefold() == 'thunar.desktop'), None)
        if not previous and scenario in ('accept', 'instances') and (app_dir / 'org.gnome.Nautilus.desktop').is_file():
            previous = 'org.gnome.Nautilus.desktop'
        assert previous, 'Install Thunar or use Nautilus for the accept or instances scenario'
        set_native_default(previous)
        installer = program.with_name('install-local.sh')
        assert installer.is_file() and os.getuid() != 0
        host(installer)
        launcher = data / 'applications' / OC_DESKTOP_ID
        assert launcher.is_file() and launcher.stat().st_uid == os.getuid()
        desktop_entry = launcher.read_text(encoding='utf-8').splitlines()
        assert 'StartupWMClass=OpenCommander' in desktop_entry
        icon = program.parent / '_internal/opencommander/assets/opencommander.png'
        assert icon.is_file() and 'Icon=' + str(icon).replace('\\', '\\\\') in desktop_entry
        assert native_default() == previous
        start(stack, ['openbox'], env, output / 'openbox.log')
        until('Openbox', lambda: '_NET_SUPPORTING_WM_CHECK(WINDOW)' in
              command('xprop', '-root', '_NET_SUPPORTING_WM_CHECK', check=False))

        def launch(log, *, position=True):
            start(stack, [program], env, output / log)
            identifier = opencommander_window()
            if position:
                place(identifier, 10, 42, 1400, 780)
            return identifier

        def request_close(identifier):
            # A consent dialog can return keyboard focus asynchronously.
            # Address the same normal close request to the exact X11 window.
            if shutil.which('wmctrl'):
                command('wmctrl', '-ic', identifier)
                close_method = 'window manager'
            else:
                command('xdotool', 'windowactivate', '--sync', identifier)
                until('main window focus', lambda: command('xdotool', 'getwindowfocus') == identifier)
                key('alt+F4')
                close_method = 'Alt+F4'
            print(f'Closing OpenCommander via {close_method}', flush=True)

        def restart(identifier, *, position=True):
            request_close(identifier)
            until('OpenCommander gracefully closed', lambda: not window(COMMANDER))
            until('profile lock released', lambda: not settings.with_name('session.lock').exists())
            return launch('opencommander-restarted.log', position=position)

        def dispatch_folder():
            # Native file managers can inherit the GIO subprocess streams
            # and keep a capture pipe open after the launcher exits.
            with (output / 'desktop-launch.log').open('ab') as log:
                subprocess.run(['gio', 'open', target.as_uri()], stdout=log, stderr=subprocess.STDOUT,
                               env=env, timeout=10, check=True)

        def open_target(identifier):
            dispatch_folder()
            expect_path(target)
            visible_file(marker.name)
            assert opencommander_window() == identifier
            assert hashlib.sha256(marker.read_bytes()).hexdigest() == marker_digest

        def install(row):
            identifier = launch_from_appfinder(stack, env, output)
            assert '"OpenCommander"' in command('xprop', '-id', identifier, 'WM_CLASS')
            until('the first-start question after App Finder launch', lambda: window(PROMPT))
            assert native_default() == previous
            row.update(launcher=launcher.name, uid=os.getuid(), folder_association_before=previous,
                       folder_association_after=native_default(), application_window=identifier)
            press_button('No')

        def first_start(row):
            identifier = launch('opencommander.log')
            until('first-run default manager consent', lambda: window(PROMPT))
            accept = scenario == 'accept'
            press_button('Yes' if accept else 'No')
            expected = OC_DESKTOP_ID if accept else previous
            until('consent stored', lambda: saved_setting(settings, 'default_manager_prompted') == 'true')
            assert native_default() == expected
            if accept:
                assert saved_setting(settings, 'previous_directory_handler') == previous
            identifier = restart(identifier)
            assert_no_new_prompt(identifier)
            if accept:
                open_target(identifier)
            else:
                dispatch_folder()
                thunar_window = until('Thunar displays the folder from the desktop',
                                      lambda: window(re.escape(target.name)))
                command('xdotool', 'windowactivate', '--sync', thunar_window)
                key('ctrl+1')
                select_thunar_icon(marker.name, bounds('thunar', 'Icon view'))
                assert hashlib.sha256(marker.read_bytes()).hexdigest() == marker_digest
            row.update(folder_association_before=previous, folder_association_after=native_default(),
                       folder=target.name, opened_with=expected, confirmed=accept, restarted=True,
                       fixture_sha256=marker_digest)

        def restore(row):
            # START-10 starts with the existing native association and a user
            # who previously declined the first-run question.
            settings.parent.mkdir(mode=0o700)
            settings.write_text('[General]\ndefault_manager_prompted=true\n', encoding='utf-8')
            identifier = launch('opencommander.log')
            assert_no_new_prompt(identifier)
            default_settings()
            control(f'The current default is {previous}')
            press_button('Make OpenCommander the default')
            control('OpenCommander is the default for folders.')
            assert native_default() == OC_DESKTOP_ID
            press_button('Close')
            open_target(identifier)
            identifier = restart(identifier)
            assert_no_new_prompt(identifier)
            default_settings()
            control('OpenCommander is the default for folders.')
            press_button('Restore previous default')
            control(f'The current default is {previous}')
            assert native_default() == previous
            press_button('Make OpenCommander the default')
            control('OpenCommander is the default for folders.')
            set_native_default('pcmanfm.desktop')
            press_button('Restore previous default')
            control('The default was changed outside OpenCommander.')
            assert native_default() == 'pcmanfm.desktop'
            row.update(initial=previous, enabled=OC_DESKTOP_ID, restored=previous, external_winner=native_default(),
                       fixture_sha256=marker_digest)

        def instances(row):
            isolated = root / 'Independent profile'
            isolated.mkdir()
            settings.parent.mkdir(mode=0o700)
            dismissed = '[General]\ndefault_manager_prompted=true\n'
            settings.write_text(dismissed, encoding='utf-8')
            (isolated / 'settings.ini').write_text(dismissed, encoding='utf-8')
            folders = {}
            for name in ('During startup', 'Existing instance', 'During quit', 'Different profile'):
                path = root / name
                path.mkdir()
                (path / (name + '.txt')).write_bytes(name.encode())
                folders[name] = path

            def check_folder(name):
                expect_path(folders[name])
                visible_file(name + '.txt')

            start(stack, [program], env, output / 'opencommander.log')
            # Wait until this profile is claimed, while the initial process
            # can still be starting its actual managed window.
            until('original session claims the profile', lambda: settings.with_name('session.lock').is_file())
            during_start = not application_windows()
            start(stack, [program, folders['During startup']], env, output / 'handoff-start.log')
            identifier = opencommander_window()
            place(identifier, 10, 42, 1400, 780)
            check_folder('During startup')
            assert application_windows() == {identifier}
            first_pid = window_process(identifier)
            assert first_pid

            host(program, folders['Existing instance'])
            check_folder('Existing instance')
            assert application_windows() == {identifier}

            # Send the folder immediately, before waiting for exit or lock release.
            request_close(identifier)
            start(stack, [program, folders['During quit']], env, output / 'handoff-close.log')
            replacement = until('next session opens after orderly quit', lambda:
                                next((value for value in application_windows()
                                      if window_process(value) not in (None, first_pid)), None))
            place(replacement, 10, 42, 1400, 780)
            check_folder('During quit')
            assert application_windows() == {replacement}

            start(stack, [program, '--state-dir', isolated, folders['Different profile']],
                  env, output / 'independent-profile.log')
            second = until('independent profile window', lambda:
                           next(iter(application_windows() - {replacement}), None))
            place(second, 10, 42, 1400, 780)
            check_folder('Different profile')
            assert application_windows() == {replacement, second}
            row.update(start_request_before_window=during_start, initial_pid=first_pid,
                       replacement_pid=window_process(replacement),
                       isolated_window=second, folder_paths={name: str(path) for name, path in folders.items()},
                       directory_association=native_default())

        def preferences(row):
            settings.parent.mkdir(mode=0o700)
            settings.write_text('[General]\ndefault_manager_prompted=true\nlanguage=en\ndark=true\n', encoding='utf-8')
            left, right, missing = (root / name for name in ('Persistent left', 'Persistent right', 'Missing local path'))
            for folder in (left, right, missing):
                folder.mkdir()
            (left / 'Left persistent marker.txt').write_bytes(b'left\n')
            (right / 'Right persistent marker.txt').write_bytes(b'right\n')
            german_path = 'Aktueller Ordnerpfad'
            identifier = launch('opencommander.log')
            navigate_to(left)
            navigate_to(right, 'right')
            command('xdotool', 'windowsize', '--sync', identifier, '1448', '810')

            def dimensions(window_id):
                geometry = command('xdotool', 'getwindowgeometry', '--shell', window_id)
                return tuple(int(re.search(rf'^{key}=(\d+)$', geometry, re.MULTILINE)[1])
                             for key in ('WIDTH', 'HEIGHT'))

            before_splitter, wide = widen_left_tree()
            original_size = dimensions(identifier)
            assert original_size == (1448, 810)

            key('ctrl+comma')
            until('English location settings', lambda: window(r'^Settings / Locations$'))
            theme, area = control('Dark appearance', role=pyatspi.ROLE_CHECK_BOX)
            assert theme.getState().contains(pyatspi.STATE_CHECKED)
            click(area)
            click(control('English', role=pyatspi.ROLE_COMBO_BOX)[1])
            click(control('Deutsch')[1])
            press_button('Fertig')
            control('Suchen')
            assert abs(left_table().x - wide) <= 3

            identifier = restart(identifier, position=False)
            expect_path(left, label=german_path)
            expect_path(right, 'right', label=german_path)
            visible_file('Left persistent marker.txt')
            visible_file('Right persistent marker.txt', 'right')
            assert dimensions(identifier) == original_size
            assert abs(left_table().x - wide) <= 3
            control('Suchen')
            key('ctrl+comma')
            theme, _ = control('Dunkles Erscheinungsbild', role=pyatspi.ROLE_CHECK_BOX)
            assert not theme.getState().contains(pyatspi.STATE_CHECKED)
            press_button('Fertig')
            assert saved_setting(settings, 'language') == 'de'
            assert saved_setting(settings, 'dark') == 'false'
            screenshot = output / 'restored-preferences.png'
            command('import', '-window', identifier, str(screenshot))
            palette = command('convert', str(screenshot), '-format', '%c', 'histogram:info:-')
            assert '#EAF0FA' in palette.upper()
            row.update(language='de', dark=False, window_size=original_size,
                       tree_expansion=wide - before_splitter, restored_left_table_x=left_table().x,
                       saved_paths=[str(left), str(right)], screenshot_sha256=hashlib.sha256(screenshot.read_bytes()).hexdigest())

            navigate_to(missing, label=german_path)
            until('the soon-missing folder is saved in the profile', lambda: saved_setting(settings, 'pane1') == str(missing))
            missing.rmdir()
            identifier = restart(identifier, position=False)
            expect_path(right, 'right', label=german_path)
            visible_file('Right persistent marker.txt', 'right')
            navigate_to(left, label=german_path)
            visible_file('Left persistent marker.txt')
            row['missing_folder_recovery'] = str(left)

        def tree_navigation(row):
            settings.parent.mkdir(mode=0o700)
            settings.write_text('[General]\ndefault_manager_prompted=true\nlanguage=en\n', encoding='utf-8')
            tree_fixture = Path(stack.enter_context(tempfile.TemporaryDirectory(prefix='oc-tree-', dir='/tmp')))
            base = tree_fixture / 'Folder tree fixture'
            levels = [base]
            for index in range(1, 4):
                name = f'Level {index} Grüße ' + 'with a long folder name ' * 5 + f'end of level {index}'
                levels.append(levels[-1] / name)
            leaf = levels[-1] / 'Reached the third level'
            leaf.mkdir(parents=True)
            # Leave enough rows below the fixture to scroll its disclosure
            # control clear of the bottom of the viewport.
            for number in range(12):
                (base.parent / f'Viewport filler {number:02d}').mkdir()
            identifier = launch('opencommander.log')
            before, wide = widen_left_tree()
            navigate_to(base)
            tree = min(visible_components('opencommander', role=pyatspi.ROLE_TREE), key=lambda area: area.x)

            def tree_row(name):
                return next((area for area in visible_components('opencommander', name=name)
                             if tree.x <= area.x < tree.x + tree.width and area.y >= tree.y), None)

            # The path field selects the folder without opening its tree branch.
            mouse((tree.x + tree.width // 2, tree.y + tree.height // 2))
            for _ in range(24):
                base_row = tree_row(base.name)
                if base_row and tree.y <= base_row.y and base_row.y + base_row.height < tree.y + tree.height - 30:
                    break
                command('xdotool', 'click', '5')
                time.sleep(0.08)
            else:
                raise AssertionError('The fixture folder did not scroll into the visible tree')
            mouse((base_row.x + 12, base_row.y + base_row.height // 2))
            command('xdotool', 'click', '1')
            expect_path(base)
            key('Right')

            for folder, child in zip(levels[1:], (*levels[2:], leaf)):
                assert tree_row(child.name) is None
                until(f'{folder.name} in the left folder tree', lambda: tree_row(folder.name))
                key('Down')
                key('Return')
                expect_path(folder)
                key('Right')
                until(f'{child.name} revealed by expanding the folder', lambda: tree_row(child.name))

            # Qt draws this scrollbar even when it omits the widget from AT-SPI.
            geometry = command('xwininfo', '-id', identifier)
            x, y = (int(re.search(rf'Absolute upper-left {axis}:\s*(\d+)', geometry)[1])
                    for axis in ('X', 'Y'))
            bar_y = tree.y + tree.height - 7
            crop = f'{tree.width - 18}x1+{tree.x - x}+{bar_y - y}'
            capture = output / 'NAV-02-horizontally-scrolled.png'
            initial = output / 'NAV-02-before-scroll.png'

            def thumb(path):
                command('import', '-window', identifier, str(path))
                rgb = subprocess.check_output(['convert', str(path), '-crop', crop, '+repage',
                                               '-depth', '8', 'rgb:-'], timeout=8)
                pixels = [index // 3 for index in range(0, len(rgb), 3) if rgb[index:index+3] == bytes.fromhex('40516b')]
                return (pixels[0], pixels[-1]) if len(pixels) >= 10 else None

            original = until('visible horizontal scrollbar thumb', lambda: thumb(initial))
            mouse((tree.x + tree.width // 2, tree.y + tree.height // 2))
            command('xdotool', 'click', '--repeat', '3', '7')
            position = until('horizontal scrollbar thumb moves',
                             lambda: moved if (moved := thumb(capture)) and moved[0] > original[0] else None)
            expect_path(levels[-1])
            row.update(expanded_levels=[path.name for path in levels[1:]],
                       scroll_thumb_before=original, scroll_thumb_after=position,
                       splitter_before=before, splitter_after=wide,
                       scrolled_screenshot_sha256=hashlib.sha256(capture.read_bytes()).hexdigest())

            identifier = restart(identifier, position=False)
            expect_path(levels[-1])
            until('tree splitter width restored', lambda: abs(left_table().x - wide) <= 3)
            row['splitter_after_restart'] = left_table().x

        case, check = {
            'install': ('START-02', install), 'accept': ('START-03', first_start),
            'decline': ('START-04', first_start), 'restore': ('START-10', restore),
            'instances': ('START-05', instances), 'preferences': ('START-07', preferences),
            'tree': ('NAV-02', tree_navigation),
        }[scenario]
        record(report, case, check)
        identifier = window(COMMANDER)
        if identifier:
            screenshot = output / 'opencommander-window.png'
            capture_application(identifier, screenshot)
            if screenshot.is_file():
                report['app_screenshot_sha256'] = hashlib.sha256(screenshot.read_bytes()).hexdigest()


def main():
    archive, program, output = (Path(value).resolve() for value in sys.argv[1:4])
    scenario = sys.argv[4]
    output.mkdir(parents=True, exist_ok=True)
    with archive.open('rb') as stream:
        digest = hashlib.file_digest(stream, 'sha256').hexdigest()
    revision = json.loads(program.with_name('SOURCE-REVISION.json').read_text(encoding='utf-8'))
    report = {'commit': revision['commit'], 'package_sha256': digest, 'display': 'X11 (Xvfb + Openbox)',
              'scenario': scenario, 'result': 'failed', 'cases': []}
    try:
        exercise(program, output, report, scenario)
        if report['cases'] and all(case['result'] == 'passed' for case in report['cases']):
            report['result'] = 'passed'
    except Exception as error:
        report['failure'] = str(error)
        traceback.print_exc()
    finally:
        (output / 'desktop-installation.json').write_text(json.dumps(report, ensure_ascii=False, indent=2) + '\n',
                                                        encoding='utf-8')
    return int(report['result'] != 'passed')


if __name__ == '__main__':
    raise SystemExit(main())
