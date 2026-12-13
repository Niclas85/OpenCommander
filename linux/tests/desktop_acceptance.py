"""Exercise local acceptance cases in the extracted Linux application on X11."""

import hashlib
import json
import os
from contextlib import ExitStack
from pathlib import Path
import subprocess
import sys
import tempfile
import traceback

import pyatspi
from gi.repository import GLib

from desktop_drag import command, mouse, nodes, place, start, until, window


def matching(name, *, side=None, role=None):
    """Read the visible OpenCommander controls, optionally in one file pane."""
    result = []
    for app in pyatspi.Registry.getDesktop(0):
        if not app or 'opencommander' not in app.name.casefold():
            continue
        for node in nodes(app):
            try:
                if node.name != name or not node.getState().contains(pyatspi.STATE_SHOWING):
                    continue
                if role is not None and node.getRole() != role:
                    continue
                area = node.queryComponent().getExtents(pyatspi.DESKTOP_COORDS)
                if area.width <= 0 or area.height <= 0 or area.x < 0 or area.y < 0:
                    continue
                if side and (area.x < 725) != (side == 'left'):
                    continue
                result.append((node, area))
            except (GLib.Error, LookupError, RuntimeError, NotImplementedError):
                continue
    return result


def control(name, **filters):
    return until(name, lambda: matching(name, **filters))[0]


def key(sequence):
    command('xdotool', 'key', '--clearmodifiers', sequence)


def click(area, *, repeat=1, modifier=None):
    mouse((area.x + min(26, area.width // 2), area.y + area.height // 2))
    if modifier:
        command('xdotool', 'keydown', modifier)
    try:
        command('xdotool', 'click', '--repeat', str(repeat), '1')
    finally:
        if modifier:
            command('xdotool', 'keyup', modifier)


def visible_file(name):
    return control(name, side='left', role=pyatspi.ROLE_TABLE_CELL)


def open_folder(folder):
    click(visible_file(folder.name)[1], repeat=2)
    expect_path(folder)


def expect_path(directory, side='left'):
    def shows_path():
        for node, _ in matching('Current folder path', side=side):
            try:
                if node.queryText().getText(0, -1) == str(directory):
                    return True
            except (GLib.Error, LookupError, RuntimeError, NotImplementedError):
                continue
        return False
    until(f'{side} path {directory.name}', shows_path)


def manifest(directory):
    return {str(path.relative_to(directory)): hashlib.sha256(path.read_bytes()).hexdigest()
            if path.is_file() else 'directory' for path in sorted(directory.rglob('*'))
            if path.is_file() or path.is_dir()}


def record(report, case, check):
    observation = {'case': case, 'result': 'failed'}
    try:
        check(observation)
        observation['result'] = 'passed'
    except (AssertionError, GLib.Error, subprocess.SubprocessError) as error:
        observation['error'] = str(error)
        traceback.print_exc()
    finally:
        report['cases'].append(observation)


def hotkey_transfer(observation, source, destination, profile, names, move):
    mode = 'move' if move else 'copy'
    toggle, area = control('Copy / Move')
    pending_mode = 'copy' if move else 'move'
    if toggle.getState().contains(pyatspi.STATE_CHECKED) != (pending_mode == 'move'):
        click(area)
    until(f'drag toggle set to {pending_mode}', lambda:
          control('Copy / Move')[0].getState().contains(pyatspi.STATE_CHECKED) == (pending_mode == 'move'))
    for index, name in enumerate(names):
        click(visible_file(name)[1], modifier='Control_L' if index else None)
    before_source, before_destination = manifest(source), manifest(destination)
    entries = {name: value for name, value in before_source.items()
               if name.split('/')[0] in names}
    assert all(name in entries and name not in before_destination for name in names)
    observation.update(operation=mode, drag_mode=pending_mode, source_before=before_source,
                       destination_before=before_destination)
    expected_source = ({name: value for name, value in before_source.items() if name not in entries}
                       if move else before_source)
    expected_destination = before_destination | entries
    try:
        key('F6' if move else 'F5')
        until(f'{mode} files and folders', lambda:
              manifest(source) == expected_source and manifest(destination) == expected_destination)

        def saved():
            history = profile / 'history.json'
            if not history.is_file():
                return None
            for operation in json.loads(history.read_text(encoding='utf-8'))['history']:
                if operation['label'] == mode and {
                        (item['source'], item['destination']) for item in operation['records']} == {
                        (str(source / name), str(destination / name)) for name in names}:
                    return operation
            return None

        operation = until(f'{mode} saved in operation history', saved)
        if not matching('History −'):
            click(control('History +')[1])
        control('2 entries · Saved · undo requires verification')
        observation.update(history_operation=operation['label'], history_record_count=len(operation['records']))
        if matching('History −'):
            click(control('History −')[1])
    finally:
        observation.update(source_after=manifest(source), destination_after=manifest(destination))


def parent_navigation(observation, source, child):
    for method in ('keyboard', 'button'):
        open_folder(child)
        if method == 'keyboard':
            key('alt+Up')
        else:
            click(control('Parent folder', side='left')[1])
        expect_path(source)
        until('departed folder is selected', lambda: any(
            node.getState().contains(pyatspi.STATE_SELECTED)
            for node, _ in matching(child.name, side='left', role=pyatspi.ROLE_TABLE_CELL)))
        observation.setdefault('returned_to_selection', []).append(method)


def history_navigation(observation, source):
    first, second, third, alternative = (source / name for name in
                                         ('Nav-A', 'Nav-A/Nav-B', 'Nav-A/Nav-B/Nav-C', 'Nav-A/Nav-New'))
    visited = []
    for folder in (first, second, third):
        open_folder(folder)
        visited.append(folder.name)
    for action, folder in (('Left', second), ('Left', first), ('Right', second)):
        key(f'alt+{action}')
        expect_path(folder)
        visited.append(folder.name)
    key('alt+Left')
    expect_path(first)
    open_folder(alternative)
    forward, _ = control('Forward', side='left')
    assert not forward.getState().contains(pyatspi.STATE_ENABLED)
    key('alt+Right')
    expect_path(alternative)
    observation.update(visited=visited + [first.name, alternative.name], forward_branch_discarded=True)
    key('alt+Up')
    expect_path(first)
    key('alt+Up')
    expect_path(source)


def hidden_refresh(observation, source, hidden):
    def rows(name):
        return matching(name, side='left', role=pyatspi.ROLE_TABLE_CELL)

    assert not rows(hidden.name)
    key('ctrl+h')
    visible_file(hidden.name)
    key('ctrl+h')
    until('hidden file omitted', lambda: not rows(hidden.name))
    new = source / 'created externally.txt'
    new.write_bytes(b'external file refresh fixture\n')
    key('ctrl+r')
    visible_file(new.name)
    assert len(rows(new.name)) == 1
    observation.update(hidden_toggle=True, refresh_visible_rows=1, sha256=hashlib.sha256(new.read_bytes()).hexdigest())


def exercise(program, output, report):
    with tempfile.TemporaryDirectory(prefix='OpenCommander local X11 ') as tmp, ExitStack() as stack:
        root = Path(tmp)
        profile, source, destination = (root / name for name in ('profile', 'Source', 'Destination'))
        for path in (profile, source, destination):
            path.mkdir()
        (profile / 'settings.ini').write_text(
            '[General]\ndefault_manager_prompted=true\nlanguage=en\nhidden=false\n', encoding='utf-8')
        for name in ('Copy folder/empty', 'Move folder/empty', 'Nav-A/Nav-B/Nav-C', 'Nav-A/Nav-New'):
            (source / name).mkdir(parents=True)
        for name in ('Copy regular.txt', 'Copy folder/Grüße.txt', 'Move regular.txt',
                     'Move folder/Grüße.txt', '.hidden fixture.txt'):
            (source / name).write_bytes(f'Fixture for {name}\n'.encode())
        env = dict(os.environ, QT_QPA_PLATFORM='xcb', QT_LINUX_ACCESSIBILITY_ALWAYS_ON='1', LANG='C.UTF-8')
        start(stack, ['openbox'], env, output / 'openbox.log')
        until('Openbox', lambda: '_NET_SUPPORTING_WM_CHECK(WINDOW)' in
              command('xprop', '-root', '_NET_SUPPORTING_WM_CHECK', check=False))
        start(stack, [program, '--state-dir', profile, '--left', source, '--right', destination],
              env, output / 'opencommander.log')
        identifier = until('OpenCommander window', lambda: window(r'^OpenCommander'))
        place(identifier, 8, 42, 1420, 800)
        command('xdotool', 'windowactivate', '--sync', identifier)
        expect_path(source)
        expect_path(destination, 'right')
        try:
            record(report, 'FILE-01', lambda row:
                   hotkey_transfer(row, source, destination, profile, ('Copy folder', 'Copy regular.txt'), False))
            record(report, 'FILE-04/F6', lambda row:
                   hotkey_transfer(row, source, destination, profile, ('Move folder', 'Move regular.txt'), True))
            record(report, 'NAV-03', lambda row: parent_navigation(row, source, source / 'Nav-A'))
            record(report, 'NAV-04', lambda row: history_navigation(row, source))
            record(report, 'NAV-08', lambda row: hidden_refresh(row, source, source / '.hidden fixture.txt'))
        finally:
            capture = output / 'opencommander-window.png'
            command('import', '-window', identifier, str(capture), check=False)
            if capture.is_file():
                report['app_screenshot_sha256'] = hashlib.sha256(capture.read_bytes()).hexdigest()


def main():
    archive, program, output = (Path(value).resolve() for value in sys.argv[1:])
    output.mkdir(parents=True, exist_ok=True)
    with archive.open('rb') as stream:
        digest = hashlib.file_digest(stream, 'sha256').hexdigest()
    revision = json.loads(program.with_name('SOURCE-REVISION.json').read_text(encoding='utf-8'))
    report = {'commit': revision['commit'], 'package_sha256': digest, 'display': 'X11 (Xvfb + Openbox)',
              'result': 'failed', 'cases': []}
    try:
        exercise(program, output, report)
        if all(case['result'] == 'passed' for case in report['cases']):
            report['result'] = 'passed'
    except Exception as error:
        report['failure'] = str(error)
        traceback.print_exc()
    finally:
        (output / 'acceptance.json').write_text(json.dumps(report, ensure_ascii=False, indent=2) + '\n',
                                               encoding='utf-8')
    return int(report['result'] != 'passed')


if __name__ == '__main__':
    raise SystemExit(main())
