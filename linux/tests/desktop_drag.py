"""Drive the extracted Linux package and Thunar with real X11 pointer events.

Run inside a private D-Bus session and Xvfb display. Accessibility locates
rows in the actual windows. Filesystem checks establish the transfer result.
"""

import ctypes
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import traceback
from contextlib import ExitStack

import pyatspi
from gi.repository import GLib


def command(*args, check=True):
    return subprocess.run(args, capture_output=True, text=True, timeout=8, check=check).stdout.strip()


def until(description, probe, timeout=12):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if value := probe():
            return value
        time.sleep(0.1)
    raise AssertionError(f'Timed out waiting for {description}')


def nodes(node):
    try:
        yield node
        for child in node:
            if child is not None:
                yield from nodes(child)
    except (GLib.Error, LookupError, RuntimeError):
        # GTK and Qt discard old accessibility objects as file lists refresh.
        return


def visible_components(application, *, name=None, role=None):
    for app in pyatspi.Registry.getDesktop(0):
        if not app or application.casefold() not in app.name.casefold():
            continue
        for node in nodes(app):
            try:
                if (name is None or node.name == name) and (role is None or node.getRole() == role):
                    if node.getState().contains(pyatspi.STATE_SHOWING):
                        area = node.queryComponent().getExtents(pyatspi.DESKTOP_COORDS)
                        if area.width > 0 and area.height > 0 and area.x >= 0 and area.y >= 0:
                            yield area
            except (GLib.Error, LookupError, RuntimeError, NotImplementedError):
                continue


def bounds(application, name, *, role=None):
    visible_text = set()

    def find():
        for app in pyatspi.Registry.getDesktop(0):
            if app and application.casefold() in app.name.casefold():
                for node in nodes(app):
                    try:
                        label = node.name
                        if label and node.getState().contains(pyatspi.STATE_SHOWING):
                            visible_text.add(label)
                        if (label == name and node.getState().contains(pyatspi.STATE_SHOWING)
                                and (role is None or node.getRole() == role)):
                            box = node.queryComponent().getExtents(pyatspi.DESKTOP_COORDS)
                            if box.width > 0 and box.height > 0 and box.x >= 0 and box.y >= 0:
                                return box
                    except (GLib.Error, LookupError, RuntimeError, NotImplementedError):
                        continue
        return None

    try:
        return until(f'{name!r} in {application}', find)
    except AssertionError as error:
        raise AssertionError(f'{error}. Visible labels: {sorted(visible_text)[:80]}') from error


def point(application, name):
    box = bounds(application, name)
    return box.x + min(24, box.width // 2), box.y + box.height // 2


def window(title):
    ids = command('xdotool', 'search', '--onlyvisible', '--name', title, check=False).splitlines()
    return ids[0] if ids else None


def place(identifier, x, y, width, height):
    command('xdotool', 'windowsize', '--sync', identifier, str(width), str(height))
    command('xdotool', 'windowmove', '--sync', identifier, str(x), str(y))


def mouse(point):
    command('xdotool', 'mousemove', str(point[0]), str(point[1]))


def xdnd_owner():
    x11 = ctypes.CDLL('libX11.so.6')
    x11.XOpenDisplay.argtypes = [ctypes.c_char_p]
    x11.XOpenDisplay.restype = ctypes.c_void_p
    x11.XInternAtom.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_int]
    x11.XInternAtom.restype = ctypes.c_ulong
    x11.XGetSelectionOwner.argtypes = [ctypes.c_void_p, ctypes.c_ulong]
    x11.XGetSelectionOwner.restype = ctypes.c_ulong
    x11.XCloseDisplay.argtypes = [ctypes.c_void_p]
    display = x11.XOpenDisplay(None)
    if display is None:
        raise RuntimeError('X11 is unavailable')
    try:
        return x11.XGetSelectionOwner(display, x11.XInternAtom(display, b'XdndSelection', 0))
    finally:
        x11.XCloseDisplay(display)


def thunar_shows(prefix):
    for app in pyatspi.Registry.getDesktop(0):
        if app and 'thunar' in app.name.casefold():
            for node in nodes(app):
                try:
                    if node.name.startswith(prefix) and node.getState().contains(pyatspi.STATE_SHOWING):
                        return True
                except (GLib.Error, LookupError, RuntimeError):
                    continue
    return False


def select_thunar_icon(name, box):
    # Thunar's icon view may omit individual icons from AT-SPI. Locate the
    # icon using its visible selection status after a physical click.
    for dy in range(24, min(box.height - 8, 180), 24):
        for dx in range(26, min(box.width - 8, 225), 30):
            hit = box.x + dx, box.y + dy
            mouse(hit)
            command('xdotool', 'click', '1')
            time.sleep(0.07)
            if thunar_shows(f'"{name}"'):
                return hit
    raise AssertionError(f'Could not select Thunar icon {name!r}')


def drag(source, target, modifier=None, *, on_threshold=None, inspect_target=None, cancel=False, inspect_cancel=None):
    modifiers = (modifier,) if isinstance(modifier, str) else (modifier or ())
    print(f'X11 drag {source} → {target} ({"+".join(modifiers) or "no modifier"})', flush=True)
    mouse(source)
    command('xdotool', 'mousedown', '1')
    try:
        time.sleep(0.12)
        # Cross the platform drag threshold while still over the originating row.
        mouse((source[0], source[1] + 14))
        time.sleep(0.2)
        if on_threshold is not None:
            on_threshold()
        print(f'Xdnd selection owner after first motion: {xdnd_owner():#x}', flush=True)
        for step in range(1, 17):
            x = source[0] + (target[0] - source[0]) * step // 16
            y = source[1] + (target[1] - source[1]) * step // 16
            mouse((x, y))
            if step == 2:
                for name in modifiers:
                    command('xdotool', 'keydown', name)
            time.sleep(0.06)
        time.sleep(0.3)
        print(f'Xdnd selection owner over target: {xdnd_owner():#x}', flush=True)
        if inspect_target is not None:
            inspect_target()
    finally:
        if cancel:
            for name in reversed(modifiers):
                command('xdotool', 'keyup', name)
            command('xdotool', 'key', 'Escape')
            time.sleep(0.15)
        try:
            if cancel and inspect_cancel is not None:
                inspect_cancel()
        finally:
            command('xdotool', 'mouseup', '1')
        if modifiers and not cancel:
            # The destination reads the held modifier when it consumes the
            # XdndDrop message, after the source has handled the release.
            time.sleep(0.2)
            for name in reversed(modifiers):
                command('xdotool', 'keyup', name)


def manifest(directory):
    return {path.name: hashlib.sha256(path.read_bytes()).hexdigest()
            for path in sorted(directory.iterdir()) if path.is_file()}


def verify_transfer(report, label, source, destination, names, gesture, *, moved=False):
    before_source, before_destination = manifest(source), manifest(destination)
    assert all(name in before_source and name not in before_destination for name in names), label
    expected_source = before_source.copy()
    expected_destination = before_destination | {name: before_source[name] for name in names}
    if moved:
        for name in names:
            del expected_source[name]
    observation = {'case': label, 'source_before': before_source, 'destination_before': before_destination}
    report['cases'].append(observation)
    try:
        gesture()
        until(label, lambda: manifest(source) == expected_source and manifest(destination) == expected_destination)
        observation['result'] = 'passed'
    except (AssertionError, subprocess.SubprocessError) as error:
        observation.update(result='failed', error=str(error))
        print(f'{label} failed: {error}', flush=True)
    finally:
        observation.update(source_after=manifest(source), destination_after=manifest(destination))


def verify_cancelled_drag(report, label, source, destination, gesture):
    before_source, before_destination = manifest(source), manifest(destination)
    observation = {'case': label, 'source_before': before_source, 'destination_before': before_destination}
    report['cases'].append(observation)
    try:
        gesture()
        time.sleep(0.4)
        assert manifest(source) == before_source and manifest(destination) == before_destination
        observation['result'] = 'passed'
    except (AssertionError, subprocess.SubprocessError) as error:
        observation.update(result='failed', error=str(error))
        print(f'{label} failed: {error}', flush=True)
    finally:
        observation.update(source_after=manifest(source), destination_after=manifest(destination))


def exercise_hover_and_scroll(report, commander_id, thunar_id, icon_view, thunar, right, hover):
    app = 'opencommander'

    def select_source():
        command('xdotool', 'windowactivate', '--sync', thunar_id)
        command('xdotool', 'key', 'Escape')
        until('Thunar cleared its selection', lambda: not thunar_shows('"Alpha.txt"'))
        alpha = select_thunar_icon('Alpha.txt', icon_view)
        command('xdotool', 'key', 'ctrl+a')
        until('both Thunar fixtures selected', lambda: thunar_shows('Selection: 2 files'))
        # The click that locates the icon and the drag must be separate
        # gestures. A fast second press is a double-click in GTK.
        time.sleep(0.5)
        return alpha

    def tree_hover():
        # Visiting a sibling brings the right pane's ancestry into view
        # without expanding the folder the drag is supposed to reveal.
        command('xdotool', 'windowactivate', '--sync', commander_id)
        mouse(point(app, 'Start hover'))
        command('xdotool', 'click', '--repeat', '2', '1')
        bounds(app, 'Sibling file.txt', role=pyatspi.ROLE_TABLE_CELL)
        command('xdotool', 'key', 'alt+Up')
        bounds(app, 'Target.txt', role=pyatspi.ROLE_TABLE_CELL)
        trees = list(visible_components(app, role=pyatspi.ROLE_TREE))
        assert len(trees) >= 2, 'Could not locate both folder trees'
        tree = max(trees, key=lambda area: area.x)

        def tree_row(name):
            return next((area for area in visible_components(app, name=name)
                         if tree.x <= area.x < tree.x + tree.width - 20), None)

        folder = until('hover folder in the right tree', lambda: tree_row(hover.name))
        if folder.y + folder.height > tree.y + tree.height - 42:
            mouse((tree.x + tree.width // 2, tree.y + tree.height // 2))
            command('xdotool', 'click', '5')
            folder = until('hover folder away from the scroll edge', lambda: tree_row(hover.name))
        target = (min(folder.x + min(12, folder.width // 2), tree.x + tree.width - 20),
                  folder.y + folder.height // 2)
        reveal = 'Revealed by hover'
        assert tree_row(reveal) is None
        drag(select_source(), target, 'Control_L', cancel=True, inspect_target=lambda:
             until('child revealed by holding the drag over its parent', lambda: tree_row(reveal)))

    verify_cancelled_drag(report, 'Thunar → tree folder hover and Escape', thunar, hover, tree_hover)

    for index in range(36):
        (right / f'Scroll {index:02d}.txt').write_bytes(b'edge scroll test\n')

    def autoscroll():
        bounds(app, 'Scroll 00.txt', role=pyatspi.ROLE_TABLE_CELL)
        last = 'Scroll 30.txt'
        assert not list(visible_components(app, name=last, role=pyatspi.ROLE_TABLE_CELL))
        tables = list(visible_components(app, role=pyatspi.ROLE_TABLE))
        assert len(tables) >= 2, 'Could not locate both file tables'
        table = max(tables, key=lambda area: area.x)
        bottom = table.x + table.width // 2, table.y + table.height - 14
        drag(select_source(), bottom, 'Control_L', cancel=True, inspect_target=lambda:
             bounds(app, last, role=pyatspi.ROLE_TABLE_CELL))

    verify_cancelled_drag(report, 'Thunar → file table edge scroll and Escape', thunar, right, autoscroll)


def start(stack, argv, env, log_path):
    log = stack.enter_context(log_path.open('w', encoding='utf-8'))
    process = subprocess.Popen(argv, env=env, stdout=log, stderr=subprocess.STDOUT)

    def stop():
        if process.poll() is None:
            process.terminate()
            try:
                process.wait(timeout=3)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait(timeout=3)

    stack.callback(stop)


def exercise(program, output, report, scenario):
    with tempfile.TemporaryDirectory(prefix='OpenCommander X11 ') as tmp, ExitStack() as stack:
        root = Path(tmp)
        profile, config, thunar, left, right = [root / name for name in
                                                ('profile', 'config', 'Thunar Fixtures', 'Left Fixtures', 'Right Fixtures')]
        for folder in (profile, config, thunar, left, right):
            folder.mkdir()
        hover = right / 'Hover here'
        (hover / 'Revealed by hover').mkdir(parents=True)
        sibling = right / 'Start hover'
        sibling.mkdir()
        (sibling / 'Sibling file.txt').write_bytes(b'known sibling\n')
        (profile / 'settings.ini').write_text('[General]\ndefault_manager_prompted=true\n', encoding='utf-8')
        for folder, name, content in (
            (thunar, 'Alpha.txt', b'first Thunar fixture\n'),
            (thunar, 'Bravo.txt', b'second Thunar fixture\n'),
            (left, 'Export.txt', b'OpenCommander outbound fixture\n'),
            (right, 'Target.txt', b'existing file in the drop folder\n'),
        ):
            (folder / name).write_bytes(content)
        env = dict(os.environ, XDG_CONFIG_HOME=str(config), XDG_DATA_HOME=str(root / 'data'),
                   QT_QPA_PLATFORM='xcb', QT_LINUX_ACCESSIBILITY_ALWAYS_ON='1',
                   QT_LOGGING_RULES='qt.qpa.xdnd.debug=true', LANG='C.UTF-8')
        start(stack, ['openbox'], env, output / 'openbox.log')
        until('Openbox', lambda: '_NET_SUPPORTING_WM_CHECK(WINDOW)' in
              command('xprop', '-root', '_NET_SUPPORTING_WM_CHECK', check=False))
        start(stack, [program, '--state-dir', profile, '--left', left, '--right', right],
              env, output / 'opencommander.log')
        start(stack, ['thunar', thunar], env, output / 'thunar.log')
        commander_id = until('OpenCommander window', lambda: window(r'^OpenCommander'))
        thunar_id = until('Thunar window', lambda: window(r'^Thunar Fixtures'))
        place(commander_id, 8, 42, 1140, 750)
        place(thunar_id, 1166, 42, 430, 750)
        for identifier in (commander_id, thunar_id):
            print(command('xwininfo', '-id', identifier).split('Corners:')[0], flush=True)
        command('xdotool', 'windowactivate', '--sync', thunar_id)
        command('xdotool', 'key', 'ctrl+1')
        try:
            icon_view = bounds('thunar', 'Icon view')
            if scenario == 'hover':
                exercise_hover_and_scroll(report, commander_id, thunar_id, icon_view, thunar, right, hover)
                report['result'] = 'passed' if all(case['result'] == 'passed' for case in report['cases']) else 'failed'
                return
            alpha = select_thunar_icon('Alpha.txt', icon_view)
            target = point('opencommander', 'Target.txt')
            command('xdotool', 'key', 'ctrl+a')
            until('both Thunar fixtures selected', lambda: thunar_shows('Selection: 2 files'))
            verify_transfer(report, 'Thunar → OpenCommander, two files with Ctrl', thunar, right,
                            ('Alpha.txt', 'Bravo.txt'), lambda: drag(alpha, target, 'Control_L'))
            # The left pane has neither file. Reuse the proven source icon
            # and selection so a prior copy cannot satisfy the move check.
            command('xdotool', 'windowactivate', '--sync', thunar_id)
            command('xdotool', 'key', 'ctrl+a')
            until('both Thunar fixtures selected', lambda: thunar_shows('Selection: 2 files'))
            verify_transfer(report, 'Thunar → OpenCommander with Shift', thunar, left,
                            ('Alpha.txt', 'Bravo.txt'),
                            lambda: drag(alpha, point('opencommander', 'Export.txt'), 'Shift_L'), moved=True)
            command('xdotool', 'windowactivate', '--sync', commander_id)
            thunar_target = icon_view.x + icon_view.width // 2, icon_view.y + icon_view.height * 3 // 4
            verify_transfer(report, 'OpenCommander → Thunar', left, thunar, ('Export.txt',),
                            lambda: drag(point('opencommander', 'Export.txt'), thunar_target, 'Control_L'))
            report['result'] = 'passed' if all(case['result'] == 'passed' for case in report['cases']) else 'failed'
        finally:
            capture = output / 'opencommander-window.png'
            command('import', '-window', commander_id, str(capture), check=False)
            if capture.is_file():
                report['app_screenshot_sha256'] = hashlib.sha256(capture.read_bytes()).hexdigest()


def main():
    archive, program, output = map(lambda value: Path(value).resolve(), sys.argv[1:4])
    scenario = sys.argv[4] if len(sys.argv) > 4 else 'transfer'
    output.mkdir(parents=True, exist_ok=True)
    with archive.open('rb') as stream:
        digest = hashlib.file_digest(stream, 'sha256').hexdigest()
    revision = json.loads(program.with_name('SOURCE-REVISION.json').read_text(encoding='utf-8'))
    report = {'commit': revision['commit'], 'package_sha256': digest, 'display': 'X11 (Xvfb + Openbox)',
              'file_manager': command('thunar', '--version').splitlines()[0], 'result': 'failed', 'cases': []}
    try:
        exercise(program, output, report, scenario)
    except Exception as error:
        report['failure'] = str(error)
        traceback.print_exc()
        for log in sorted(output.glob('*.log')):
            print(f'\n{log.name}\n' + log.read_text(encoding='utf-8', errors='replace')[-6000:], flush=True)
    finally:
        (output / 'desktop-drag.json').write_text(json.dumps(report, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
    return int(report['result'] != 'passed')


if __name__ == '__main__':
    raise SystemExit(main())
