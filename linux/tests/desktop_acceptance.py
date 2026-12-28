"""Exercise local acceptance cases in the extracted Linux application on X11."""

import argparse
import hashlib
import json
import os
from contextlib import ExitStack, closing
from datetime import datetime
from pathlib import Path
import re
import sqlite3
import stat
import subprocess
import tempfile
import time
import traceback
from zipfile import ZipFile

import pyatspi
from gi.repository import GLib

from desktop_drag import command, drag, mouse, nodes, place, start, until, window, xdnd_owner


def matching(name, *, side=None, role=None, contains=False, dialog=None, first_only=False):
    """Read the visible OpenCommander controls, optionally in one file pane."""
    result = []
    for app in pyatspi.Registry.getDesktop(0):
        if not app or 'opencommander' not in app.name.casefold():
            continue
        def dialog_roots():
            for node in nodes(app):
                try:
                    if node.getRole() in (pyatspi.ROLE_DIALOG, pyatspi.ROLE_FRAME) and node.name == dialog:
                        yield node
                except (GLib.Error, LookupError, RuntimeError):
                    continue

        roots = (app,) if dialog is None else dialog_roots()
        for node in (node for root in roots for node in nodes(root)):
            try:
                label = node.name or ''
                if label != name and not (contains and name in label):
                    continue
                if not node.getState().contains(pyatspi.STATE_SHOWING):
                    continue
                if role is not None and node.getRole() != role:
                    continue
                area = node.queryComponent().getExtents(pyatspi.DESKTOP_COORDS)
                if area.width <= 0 or area.height <= 0 or area.x < 0 or area.y < 0:
                    continue
                if side and (area.x < 725) != (side == 'left'):
                    continue
                result.append((node, area))
                if first_only:
                    # Stop the remote AT-SPI walk once the requested control is
                    # validated. Other callers still need every visible match.
                    return result
            except (GLib.Error, LookupError, RuntimeError, NotImplementedError):
                continue
    return result


def control(name, **filters):
    return until(name, lambda: matching(name, first_only=True, **filters))[0]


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


def visible_file(name, side='left'):
    return control(name, side=side, role=pyatspi.ROLE_TABLE_CELL)


def open_folder(folder):
    click(visible_file(folder.name)[1], repeat=2)
    expect_path(folder)


def expect_path(directory, side='left', *, label='Current folder path'):
    def shows_path():
        for node, _ in matching(label, side=side):
            try:
                if node.queryText().getText(0, -1) == str(directory):
                    return True
            except (GLib.Error, LookupError, RuntimeError, NotImplementedError):
                continue
        return False
    until(f'{side} path {directory.name}', shows_path)


def navigate_to(directory, side='left', *, label='Current folder path'):
    click(control(label, side=side)[1])
    key('ctrl+a')
    command('xdotool', 'type', '--clearmodifiers', str(directory))
    key('Return')
    expect_path(directory, side, label=label)


def manifest(directory):
    return {str(path.relative_to(directory)): hashlib.sha256(path.read_bytes()).hexdigest()
            if path.is_file() else 'directory' for path in sorted(directory.rglob('*'))
            if path.is_file() or path.is_dir()}


def saved_transfers(profile, *, finished=False):
    database = (profile / 'transfers.sqlite3').as_uri() + '?mode=ro'
    query = 'SELECT data FROM finished_cards' if finished else 'SELECT data FROM jobs'
    with closing(sqlite3.connect(database, uri=True, timeout=2)) as db:
        return [json.loads(payload) for (payload,) in db.execute(query)]


def verify_copy_undo(directory, before, after):
    """Check the ordinary namespace and the bytes retained by Undo."""
    outputs = {name: value for name, value in after.items() if name not in before}
    assert outputs, 'No newly published outputs to undo'

    def recovery_manifest():
        restored = {}
        ordinary = {}
        for name, value in manifest(directory).items():
            owner, _, relative = name.partition('/')
            if owner.startswith('.OpenCommanderUndo-') and owner not in before:
                if relative:
                    if relative in restored:
                        raise AssertionError(f'Duplicate recovery entry {relative}')
                    restored[relative] = value
            else:
                ordinary[name] = value
        return restored if ordinary == before and restored == outputs else None

    return until('undo restores the original directory and retains only the extracted entries', recovery_manifest)


def local_drag_modes(observation, root, profile, output, identifier):
    source, target = root / 'Drag sources', root / 'Drag targets'
    source.mkdir()
    target.mkdir()
    destinations = [target / 'Target A', target / 'Target B']
    for directory in destinations:
        directory.mkdir()
    cases = (
        ('01 Toggle copy.txt', 'copy', (), 'copy', destinations[0]),
        ('02 Toggle move.txt', 'move', (), 'move', destinations[1]),
        ('03 Ctrl copy.txt', 'move', ('Control_L',), 'copy', destinations[0]),
        ('04 Shift move', 'copy', ('Shift_L',), 'move', destinations[1]),
        ('05 Blocked.txt', 'copy', ('Control_L', 'Shift_L'), 'blocked', destinations[0]),
    )
    for name, _, _, _, _ in cases:
        item = source / name
        if name.endswith('.txt'):
            item.write_bytes(name.encode())
        else:
            item.mkdir()
            (item / 'Grüße.txt').write_bytes(b'nested drag fixture\n')
    navigate_to(source)
    navigate_to(target, 'right')
    history_file = profile / 'history.json'
    observation['gestures'] = []

    def saved_history():
        return json.loads(history_file.read_text(encoding='utf-8'))['history'] if history_file.is_file() else []

    def center(area):
        return area.x + min(26, area.width // 2), area.y + area.height // 2

    for index, (name, selected_mode, modifiers, action, directory) in enumerate(cases, 1):
        toggle, area = control('Copy / Move')
        if toggle.getState().contains(pyatspi.STATE_CHECKED) != (selected_mode == 'move'):
            click(area)
        until(f'drag toggle shows {selected_mode}', lambda:
              control('Copy / Move')[0].getState().contains(pyatspi.STATE_CHECKED) == (selected_mode == 'move'))
        original, existing = manifest(source), manifest(target)
        history_before = saved_history()
        entries = {key: value for key, value in original.items() if key.split('/')[0] == name}
        assert entries
        row = {'name': name, 'mode': selected_mode, 'modifiers': modifiers, 'action': action,
               'source_before': original, 'destination_before': existing}
        observation['gestures'].append(row)

        def inspect_preview():
            assert manifest(source) == original and manifest(target) == existing
            assert saved_history() == history_before
            screenshot = output / f'FILE-03-{index}-{action}.png'
            command('import', '-window', identifier, str(screenshot))
            row['preview_sha256'] = hashlib.sha256(screenshot.read_bytes()).hexdigest()

        drag(center(visible_file(name)[1]), center(visible_file(directory.name, 'right')[1]), modifiers,
             inspect_target=inspect_preview)
        if action == 'blocked':
            time.sleep(0.6)
            assert manifest(source) == original and manifest(target) == existing and saved_history() == history_before
        else:
            expected = existing | {f'{directory.name}/{key}': value for key, value in entries.items()}
            remaining = {key: value for key, value in original.items() if key not in entries} if action == 'move' else original
            until(f'{action} publishes only the chosen entries', lambda:
                  manifest(source) == remaining and manifest(target) == expected)
            until(f'{action} entry saved in history', lambda:
                  any(op['label'] == action and any(entry['source'] == str(source / name) and
                      entry['destination'] == str(directory / name) for entry in op['records'])
                      for op in saved_history()))
        row.update(source_after=manifest(source), destination_after=manifest(target))


def copy_failures(observation, root, profile, output, identifier, volume):
    assert volume.is_mount() and not list(volume.iterdir()) and os.geteuid() != 0
    assert volume.stat().st_dev != root.stat().st_dev
    stats = os.statvfs(volume)
    assert 3 * 1024**2 < stats.f_bavail * stats.f_frsize <= 8 * 1024**2
    observation['volume_bytes'] = stats.f_blocks * stats.f_frsize

    def active_failure(directory, error_key):
        return next((job for job in saved_transfers(profile) if job['directory'] == str(directory)
                     and job['status'] == 'blocked'
                     and any(error.get('key') == error_key for error in job.get('errors', []))), None)

    def show_error(item, explanation, screenshot, *, expected='Stopped – error'):
        click(control('Errors (1)')[1])
        _, title = until('blocked copy shown in the Errors list', lambda: next(
            (pair for pair in matching(f'Copy · {item}', contains=True) if expected in pair[0].name), None))
        details = until('details control of the blocked copy', lambda: next(
            (area for _, area in matching('Show details') if abs(area.y - title.y) < title.height), None))
        click(details)
        label, _ = control(explanation, contains=True)
        capture = output / screenshot
        command('import', '-window', identifier, str(capture))
        return label.name, hashlib.sha256(capture.read_bytes()).hexdigest()

    def resume(identifier):
        click(control('Resume', role=pyatspi.ROLE_PUSH_BUTTON)[1])
        until('the same saved copy completes after Resume', lambda: any(
            row['id'] == identifier and row['status'] == 'complete' for row in saved_transfers(profile, finished=True)))

    restricted_source, restricted = root / 'Permission source', root / 'Permission target'
    restricted_source.mkdir()
    restricted.mkdir()
    denied = restricted_source / 'Permission fixture.txt'
    denied.write_bytes(b'source must survive a denied copy\n')
    original = manifest(restricted_source)
    restricted.chmod(0o500)
    try:
        assert not os.access(restricted, os.W_OK)
        navigate_to(restricted, 'right')
        navigate_to(restricted_source)
        click(visible_file(denied.name)[1])
        key('F5')
        job = until('permission failure in saved job', lambda: active_failure(restricted, 'history_error_permission'))
        message, screenshot = show_error(denied.name, 'Access denied or the drive is read-only',
                                         'FILE-11-permission.png')
        assert not manifest(restricted) and manifest(restricted_source) == original
        observation['permission'] = {'job': job['id'], 'message': message, 'preview_sha256': screenshot,
                                     'source': original, 'destination_on_error': manifest(restricted)}
    finally:
        restricted.chmod(0o700)
    resume(job['id'])
    assert manifest(restricted) == manifest(restricted_source) == original
    observation['permission']['after_resume'] = manifest(restricted)

    source = root / 'Volume source'
    source.mkdir()
    first, second = source / '01 Complete.txt', source / '02 More space needed.bin'
    first.write_bytes(b'completed before the volume was full\n')
    second.write_bytes(b'V' * (2 * 1024**2))
    original = manifest(source)
    filler = volume / 'Test allocation.bin'
    with filler.open('wb') as stream:
        os.posix_fallocate(stream.fileno(), 0, 3 * 1024**2)
    try:
        stats = os.statvfs(volume)
        assert 0 < stats.f_bavail * stats.f_frsize < second.stat().st_size
        navigate_to(volume, 'right')
        navigate_to(source)
        click(visible_file(first.name)[1])
        click(visible_file(second.name)[1], modifier='Control_L')
        key('F5')
        job = until('ENOSPC recorded for the volume copy', lambda: active_failure(volume, 'history_error_space'))
        completed = volume / first.name
        assert hashlib.sha256(completed.read_bytes()).hexdigest() == original[first.name]
        assert not (volume / second.name).exists() and manifest(source) == original
        retained_inode = completed.stat().st_ino
        observation['enospc'] = {'job': job['id'], 'source': original, 'destination_on_error': manifest(volume),
                                 'retained_inode': retained_inode}
        message, screenshot = show_error(first.name, 'There is not enough free space', 'FILE-11-enospc.png',
                                         expected='Not enough free space on destination drive')
        assert second.name in message or second.name in job['errors'][-1]['message']
        observation['enospc'].update(message=message, preview_sha256=screenshot)
    finally:
        filler.unlink()
    resume(job['id'])
    assert manifest(volume) == manifest(source) == original
    assert completed.stat().st_ino == retained_inode
    observation['enospc']['after_resume'] = manifest(volume)


def recursive_target_guards(observation, root, profile, output, identifier):
    parent = root / 'Path guard test'
    source = parent / 'Protected folder'
    child = source / 'Existing child'
    child.mkdir(parents=True)
    (source / 'Keep original.txt').write_bytes(b'protected source\n')
    (child / 'Keep child.txt').write_bytes(b'protected descendant\n')
    alias = root / 'Alias for the child'
    alias.symlink_to(child, target_is_directory=True)
    original = manifest(parent)
    history_file = profile / 'history.json'

    def history():
        return json.loads(history_file.read_text(encoding='utf-8'))['history'] if history_file.is_file() else []

    history_before = history()
    observation.update(original=original, operations=[])
    navigate_to(parent)

    for index, (directory, shortcut) in enumerate(((child, 'F5'), (child, 'F6'), (alias, 'F5')), 1):
        route = {str(directory), str(directory.resolve())}
        navigate_to(directory, 'right')
        click(visible_file(source.name)[1])
        key(shortcut)
        rejected = until('copy into the source subtree was blocked', lambda: next(
            (job for job in saved_transfers(profile) if job['status'] == 'blocked'
             and job['directory'] in route and job['sources'] == [str(source)]), None))
        assert manifest(parent) == original and alias.readlink() == child
        click(control('Errors (1)')[1])
        card, card_area = until('blocked subtree operation visible', lambda: next(
            (pair for pair in matching(source.name, contains=True) if 'Stopped – error' in pair[0].name), None))
        card_text = card.name
        details = until('details control on the blocked card', lambda: next(
            (area for _, area in matching('Show details') if abs(area.y - card_area.y) < card_area.height), None))
        click(details)
        reason, _ = control('A folder cannot be copied into itself:', contains=True)
        explanation = reason.name
        capture = output / f'FILE-09-rejected-{index}.png'
        command('import', '-window', identifier, str(capture))
        click(control('Cancel', role=pyatspi.ROLE_PUSH_BUTTON)[1])
        until('the blocked operation was cancelled', lambda: any(
            job['id'] == rejected['id'] and job['status'] == 'cancelled'
            for job in saved_transfers(profile, finished=True)))
        observation['operations'].append(dict(shortcut=shortcut, target=str(directory), reason=explanation,
                                              card=card_text, result='rejected and cancelled',
                                              screenshot_sha256=hashlib.sha256(capture.read_bytes()).hexdigest()))

    navigate_to(parent, 'right')
    click(visible_file(source.name)[1])
    finished = {job['id'] for job in saved_transfers(profile, finished=True)}
    key('F6')
    until('same-path move settled', lambda: any(
        job['id'] not in finished and job['status'] == 'complete'
        and job['sources'] == [str(source)] and job['directory'] == str(parent)
        for job in saved_transfers(profile, finished=True)))
    assert history() == history_before
    assert manifest(parent) == original and alias.readlink() == child
    observation.update(after=manifest(parent), identical_move='no files or history changed')


def record(report, case, check):
    observation = {'case': case, 'result': 'failed'}
    print(f'Starting {case}', flush=True)
    try:
        check(observation)
        observation['result'] = 'passed'
    except (AssertionError, GLib.Error, subprocess.SubprocessError) as error:
        observation['error'] = str(error)
        traceback.print_exc()
    finally:
        report['cases'].append(observation)
        print(f'{case}: {observation["result"]}', flush=True)


def hotkey_transfer(observation, source, destination, profile, names, move, output):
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
        observation.update(history_operation=operation['label'], history_record_count=len(operation['records']),
                           history_routes=[[item['source'], item['destination']] for item in operation['records']])
        if not matching('History −'):
            click(control('History +')[1])
        try:
            control('OpenCommander trash')
            capture = output / f'{observation["case"].replace("/", "-")}-history.png'
            command('import', '-window', window(r'^OpenCommander'), str(capture))
            observation['history_screenshot_sha256'] = hashlib.sha256(capture.read_bytes()).hexdigest()
        finally:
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


def launch_folder(observation, program, profile, env, source, destination):
    # Always start outside the target so each request must reach the old window.
    uri = destination.as_uri()
    forms = {'absolute': str(destination), 'file URL': uri, 'localhost URL': uri.replace('file:///', 'file://localhost/')}
    for name, folder in forms.items():
        navigate_to(source)
        result = subprocess.run([program, '--state-dir', profile, folder], env=env, text=True,
                                capture_output=True, timeout=10)
        assert result.returncode == 0, result.stderr
        expect_path(destination)
        observation.setdefault('opened', []).append(name)
    invalid = subprocess.run([program, '--state-dir', profile, uri.replace('file:///', 'file://remote.invalid/')],
                             env=env, text=True, capture_output=True, timeout=10)
    assert invalid.returncode == 2 and ('folder' in invalid.stderr.lower() or 'url' in invalid.stderr.lower())
    expect_path(destination)
    observation['invalid_url_rejected'] = True
    navigate_to(source)


def independent_panes(observation, root):
    left, right = root / 'Left choice', root / 'Right choice'
    left.mkdir()
    right.mkdir()
    (left / 'Left only.txt').write_bytes(b'from the left pane\n')
    (right / 'Right only.txt').write_bytes(b'from the right pane\n')
    original_left, original_right = manifest(left), manifest(right)
    navigate_to(left)
    navigate_to(right, 'right')
    expect_path(left)
    click(visible_file('Right only.txt', 'right')[1])
    control('RIGHT  •  ACTIVE', side='right')
    key('F5')
    until('right selection copied to the left', lambda: manifest(left) == original_left | original_right)
    assert manifest(right) == original_right
    click(visible_file('Left only.txt')[1])
    control('LEFT  •  ACTIVE', side='left')
    key('F5')
    until('left selection copied to the right', lambda: manifest(right) == original_left | original_right)
    expect_path(left)
    expect_path(right, 'right')
    observation.update(left_before=original_left, right_before=original_right,
                       left_after=manifest(left), right_after=manifest(right))


def sort_and_filter(observation, root):
    source, destination = root / 'Sort files', root / 'Sorted copy target'
    source.mkdir()
    destination.mkdir()
    names = ('Alpha-keep.txt', 'Bravo-other.txt', 'Charlie-keep.txt')
    for name, size, day in zip(names, (32, 8, 16), (1, 2, 0)):
        path = source / name
        path.write_bytes(b'x' * size)
        timestamp = 1_750_000_000 + day * 86400
        os.utime(path, (timestamp, timestamp))
    navigate_to(destination, 'right')
    navigate_to(source)
    source_before = manifest(source)

    def order():
        rows = [(area.y, name) for name in names for _, area in
                matching(name, side='left', role=pyatspi.ROLE_TABLE_CELL)]
        return tuple(name for _, name in sorted(rows))

    previous = until('all sortable fixtures visible', lambda: order() if len(order()) == len(names) else None)
    observed = {}
    for column, ascending in zip(('Name', 'Size', 'Date'),
                                 (names, (names[1], names[2], names[0]), (names[2], names[0], names[1]))):
        head = control(column, side='left')[1]
        expected = (ascending, ascending[::-1])
        click(head)

        def sorted_by_column():
            displayed = order()
            return displayed if displayed in expected and displayed != previous else None

        first = until(f'{column} sort changed the file order', sorted_by_column)
        time.sleep(0.5)
        click(head)
        second = first[::-1]
        until(f'{column} ordered in the opposite direction', lambda: order() == second)
        observed[column] = [first, second]
        previous = second

    click(visible_file(names[1])[1])
    click(control('Filter files in this folder', side='left')[1])
    command('xdotool', 'type', '--clearmodifiers', 'KEEP')
    until('case-insensitive filter shows only matching entries', lambda: set(order()) == {names[0], names[2]})
    key('F5')
    control('Select files or folders first.')
    assert not manifest(destination)
    click(visible_file(names[2])[1])
    key('F5')
    copied = {names[2]: source_before[names[2]]}
    until('copy transferred only the selected visible file', lambda: manifest(destination) == copied)
    click(control('Clear filter', side='left')[1])
    until('all files and the selected sort are restored', lambda: order() == previous)
    assert manifest(source) == source_before
    observation.update(order=observed, source_before=source_before, source_after=manifest(source),
                       destination_before={}, destination_after=manifest(destination))


def select_filtered(observation, root):
    left, right = root / 'Selection', root / 'Filtered target'
    left.mkdir()
    right.mkdir()
    names = ['A-pick.txt', 'B-other.txt', 'C-pick.txt', 'D-other.txt']
    for name in names:
        (left / name).write_bytes(name.encode())
    navigate_to(left)
    navigate_to(right, 'right')

    def selected(expected):
        def verify():
            picked = {name for name in names if any(node.getState().contains(pyatspi.STATE_SELECTED)
                      for node, _ in matching(name, side='left', role=pyatspi.ROLE_TABLE_CELL))}
            return picked == set(expected)
        until(f'selection {expected}', verify)

    click(visible_file(names[0])[1])
    selected(names[:1])
    click(visible_file(names[2])[1], modifier='Control_L')
    selected(names[::2])
    click(visible_file(names[0])[1])
    click(visible_file(names[2])[1], modifier='Shift_L')
    selected(names[:3])
    key('ctrl+a')
    selected(names)
    click(control('Filter files in this folder', side='left')[1])
    command('xdotool', 'type', '--clearmodifiers', 'pick')
    until('filter excludes other files', lambda: not matching(names[1], side='left', role=pyatspi.ROLE_TABLE_CELL))
    click(visible_file(names[0])[1])
    key('ctrl+a')
    selected(names[::2])
    before = manifest(left)
    expected = {name: before[name] for name in names[::2]}
    key('F5')
    until('only intended files were copied', lambda: manifest(right) == expected)
    assert manifest(left) == before
    observation.update(source_before=before, source_after=manifest(left), destination_before={},
                       destination_after=manifest(right), selection_modes=['single', 'Ctrl', 'Shift', 'Ctrl+A', 'filtered Ctrl+A'])


def replace_text(value):
    # The runner's US keymap can paste Unicode through the X clipboard.
    subprocess.run(['xclip', '-selection', 'clipboard'], input=value.encode(),
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=5, check=True)
    key('ctrl+a')
    key('ctrl+v')


def submit_name(dialog, value):
    until(f'{dialog} dialog', lambda: window(f'^{dialog}$'))
    replace_text(value)
    key('Return')
    until(f'{dialog} dismissed', lambda: not window(f'^{dialog}$'))


def rename_and_create(observation, root):
    folder = root / 'File operations'
    folder.mkdir()
    name, renamed, conflict = 'Before.txt', 'Grüße 日本語.txt', 'Occupied.txt'
    (folder / name).write_bytes(b'file to rename\n')
    (folder / conflict).write_bytes(b'do not replace\n')
    before = manifest(folder)
    navigate_to(folder)
    click(visible_file(name)[1])
    key('F2')
    submit_name('Rename', renamed)
    expected = {renamed: before[name], conflict: before[conflict]}
    until('Unicode rename on disk', lambda: manifest(folder) == expected)
    visible_file(renamed)
    errors = []
    for invalid, message in (
        (conflict, 'An item already exists at the destination. Existing data will not be replaced.'),
        ('../escape.txt', 'Ungültiger Dateiname. / Invalid filename.'),
    ):
        click(visible_file(renamed)[1])
        key('F2')
        submit_name('Rename', invalid)
        control(message)
        assert manifest(folder) == expected and not (root / 'escape.txt').exists()
        errors.append(message)
    key('ctrl+shift+n')
    submit_name('New folder', 'Neuer Ordner É')
    expected['Neuer Ordner É'] = 'directory'
    until('new folder on disk', lambda: manifest(folder) == expected)
    visible_file('Neuer Ordner É')
    observation.update(before=before, after=manifest(folder), rejected=errors)


def recoverable_removal(observation, root, profile):
    folder = root / 'Recoverable trash'
    folder.mkdir()
    names = ('Keep during cancel.txt', 'Also restore.txt')
    for name in names:
        (folder / name).write_bytes(name.encode())
    before = manifest(folder)
    navigate_to(folder)
    click(visible_file(names[0])[1])
    key('ctrl+a')
    for choice in ('No', 'Yes'):
        key('Delete')
        until('remove confirmation', lambda: window('^Remove$'))
        click(control(choice)[1])
        until('remove confirmation dismissed', lambda: not window('^Remove$'))
        if choice == 'No':
            assert manifest(folder) == before
    until('original file names absent', lambda: all(not (folder / name).exists() for name in names))

    def published_trash():
        history = profile / 'history.json'
        if history.is_file():
            return next((item for item in json.loads(history.read_text())['history']
                         if item['label'] == 'trash' and len(item['records']) == len(names)), None)
        return None

    operation = until('two trash records in history', published_trash)
    backups = {}
    for entry in operation['records']:
        source, target = Path(entry['source']), Path(entry['destination'])
        assert source.parent == target.parent.parent == folder
        assert target.parent.name.startswith('.OpenCommanderTrash-')
        backups[source.name] = hashlib.sha256(target.read_bytes()).hexdigest()
    assert backups == before
    key('ctrl+z')
    until('original file bytes restored', lambda: all((folder / name).is_file()
          and hashlib.sha256((folder / name).read_bytes()).hexdigest() == before[name] for name in names))
    observation.update(before=before, after_cancel=before, recovery_bytes=backups, after_undo=manifest(folder))


def archive_extraction_conflict(observation, root, profile):
    source, destination = root / 'Archive source', root / 'Archive destination'
    source.mkdir()
    destination.mkdir()
    archive = source / 'Conflict fixture.zip'
    payload = b'bytes inside the archive\n'
    with ZipFile(archive, 'w') as bundle:
        bundle.writestr('Conflict.txt', payload)
    (destination / 'Conflict.txt').write_bytes(b'original destination bytes\n')
    (destination / 'Unrelated.txt').write_bytes(b'an unrelated destination file\n')
    source_before, destination_before = manifest(source), manifest(destination)
    observation.update(source_before=source_before, destination_before=destination_before)

    navigate_to(destination, 'right')
    navigate_to(source)
    click(visible_file(archive.name)[1], repeat=2)
    visible_file('Conflict.txt')
    key('F5')
    output_name = 'Conflict (2).txt'
    extracted = destination_before | {output_name: hashlib.sha256(payload).hexdigest()}
    until('extraction keeps both files', lambda: manifest(destination) == extracted)
    visible_file(output_name, 'right')

    def extraction_record():
        history = profile / 'history.json'
        if history.is_file():
            return next((item for item in json.loads(history.read_text(encoding='utf-8'))['history']
                         if item['label'] == 'extract' and [
                             record['destination'] for record in item['records']
                         ] == [str(destination / output_name)]), None)
        return None

    operation = until('extraction recorded in history', extraction_record)
    observation.update(destination_after_extraction=manifest(destination), history_operation=operation['label'])
    until('Undo ready', lambda: any(node.getState().contains(pyatspi.STATE_SENSITIVE)
                                   for node, _ in matching('Undo', role=pyatspi.ROLE_PUSH_BUTTON)))
    key('ctrl+z')
    observation['undo_recovery'] = verify_copy_undo(destination, destination_before, extracted)
    until('file list refreshes after undo', lambda: not matching(output_name, side='right'))
    assert manifest(source) == source_before
    observation.update(source_after=manifest(source), destination_after_undo=manifest(destination))


def jpeg_preview(observation, root, output, main_window):
    folder = root / 'Preview images'
    folder.mkdir()
    entries = [('01 Red.jpg', '#f02020', 0), ('02 Green.jpeg', '#20f020', 1), ('03 Blue.jpg', '#2020f0', 2)]
    for name, color, _ in entries:
        command('convert', '-size', '420x300', f'xc:{color}', str(folder / name))
    before = manifest(folder)
    navigate_to(folder)

    def image_rows():
        return tuple(visible_file(name)[1].y for name, _, _ in entries)

    positions = image_rows()
    for _ in range(2):
        if positions == tuple(sorted(positions)):
            break
        click(control('Name', side='left')[1])
        previous = positions
        positions = until('image order changes', lambda: order if (order := image_rows()) != previous else None)
        time.sleep(0.5)
    assert positions == tuple(sorted(positions))
    observations = []
    click(visible_file(entries[0][0])[1])
    key('space')
    try:
        for index, (name, _, channel) in enumerate([*entries, entries[1], entries[0]]):
            if index:
                key('Right' if index < len(entries) else 'Left')
            identifier = until(f'media preview for {name}', lambda: window(f'^{name}$'))
            capture = output / f'MEDIA-01-frame-{index + 1}.png'

            def captured_image():
                command('import', '-window', identifier, str(capture))
                values = [float(value) for value in command(
                    'convert', str(capture), '-format',
                    '%[fx:p{w/2,h/2}.r] %[fx:p{w/2,h/2}.g] %[fx:p{w/2,h/2}.b]', 'info:').split()]
                return values[channel] > 0.8 and all(value < 0.25 for i, value in enumerate(values) if i != channel)

            until(f'visible rendered image {name}', captured_image)
            observations.append({'file': name, 'screenshot_sha256': hashlib.sha256(capture.read_bytes()).hexdigest()})
    finally:
        if command('xdotool', 'getactivewindow') != main_window:
            key('Escape')
    until('focus returned to OpenCommander', lambda: command('xdotool', 'getactivewindow') == main_window)
    expect_path(folder)
    assert manifest(folder) == before
    observation.update(sequence=observations, files=before)


def verify_media_cases(report, root, output, identifier, scratch):
    def open_viewer(name):
        click(visible_file(name)[1])
        key('space')
        return media_window(name)

    def media_window(name):
        return until(f'media window for {name}', lambda: window(f'^{re.escape(name)}$'))

    def dismiss(name):
        if window(f'^{re.escape(name)}$'):
            key('Escape')
        until('focus returns to OpenCommander', lambda: command('xdotool', 'getactivewindow') == identifier)

    def rendered(viewer, label, channel):
        capture = output / f'{label}.png'

        def color_matches():
            command('import', '-window', viewer, str(capture))
            rgb = [float(value) for value in command(
                'convert', str(capture), '-format', '%[fx:p{w/2,h/2}.r] %[fx:p{w/2,h/2}.g] %[fx:p{w/2,h/2}.b]',
                'info:').split()]
            return rgb[channel] > 0.8 and all(component < 0.24 for index, component in enumerate(rgb) if index != channel)

        until(f'expected image renders in {label}', color_matches)
        return hashlib.sha256(capture.read_bytes()).hexdigest()

    def formats(row):
        folder = root / 'Formats'
        folder.mkdir()
        images = [('Red.png', '#f02020'), ('Green.webp', '#20f020'), ('Blue.gif', '#2020f0')]
        for name, color in images:
            command('convert', '-size', '144x96', f'xc:{color}', str(folder / name))
        (folder / 'Truncated.png').write_bytes(b'\x89PNG\r\n\x1a\n\0\0')
        (folder / 'Renamed text.png').write_bytes(b'text file with an image extension\n')
        pipe = folder / 'Live pipe.png'
        os.mkfifo(pipe, 0o600)
        pipe_inode = pipe.lstat().st_ino
        row['files_before'] = manifest(folder)
        navigate_to(folder)
        row['formats'] = {}
        for channel, (name, _) in enumerate(images):
            viewer = open_viewer(name)
            try:
                row['formats'][name] = rendered(viewer, f'MEDIA-03-format-{channel}', channel)
            finally:
                dismiss(name)
        row['rejected'] = {}
        for index, (name, expected) in enumerate((
            ('Truncated.png', ('Unable to read image data', 'Unsupported image format', 'Invalid')),
            ('Renamed text.png', ('Unsupported image format', 'Unable to read image data')),
            (pipe.name, ('Image preview requires a regular file',)),
        )):
            viewer = open_viewer(name)
            try:
                error = until(f'visible preview error for {name}', lambda: next(
                    (node.name for phrase in expected for node, _ in matching(phrase, contains=True, dialog=name)), None))
                assert not control('Remove', role=pyatspi.ROLE_PUSH_BUTTON, dialog=name)[0].getState().contains(
                    pyatspi.STATE_ENABLED)
                capture = output / f'MEDIA-03-rejected-{index}.png'
                command('import', '-window', viewer, str(capture))
                row['rejected'][name] = dict(message=error, sha256=hashlib.sha256(capture.read_bytes()).hexdigest())
            finally:
                dismiss(name)
        assert row['files_before'] == manifest(folder)
        assert stat.S_ISFIFO(pipe.lstat().st_mode) and pipe.lstat().st_ino == pipe_inode

    def single_image(row):
        folder = root / 'One picture'
        folder.mkdir()
        name = 'Only image.png'
        item = folder / name
        command('convert', '-size', '144x96', 'xc:#f02020', str(item))
        original = hashlib.sha256(item.read_bytes()).hexdigest()
        navigate_to(folder)
        viewer = open_viewer(name)
        row['single_image_sha256'] = rendered(viewer, 'MEDIA-08-single', 0)
        for caption, sequence in (('Previous media', 'Left'), ('Next media', 'Right')):
            assert not control(caption, role=pyatspi.ROLE_PUSH_BUTTON, dialog=name)[0].getState().contains(
                pyatspi.STATE_ENABLED)
            key(sequence)
            assert media_window(name) == viewer
        click(control('Remove', role=pyatspi.ROLE_PUSH_BUTTON, dialog=name)[1])
        until('image remove confirmation', lambda: window('^Remove$'))
        click(control('Yes', role=pyatspi.ROLE_PUSH_BUTTON)[1])
        until('preview closes after removing the last image', lambda: not window(f'^{re.escape(name)}$'))
        expect_path(folder)
        until('removed image disappears from the file list', lambda: not item.exists() and not matching(name, side='left'))
        control('This folder is empty.', contains=True)
        empty = output / 'MEDIA-08-empty.png'
        command('import', '-window', identifier, str(empty))
        key('ctrl+z')
        until('Undo restores the same image', lambda: item.is_file() and hashlib.sha256(item.read_bytes()).hexdigest() == original)
        visible_file(name)
        row.update(image_sha256=original, empty_sha256=hashlib.sha256(empty.read_bytes()).hexdigest(),
                   restored_sha256=hashlib.sha256(item.read_bytes()).hexdigest())

    def archive_images(row):
        folder = root / 'Archived media'
        folder.mkdir()
        container = folder / 'Pictures.zip'
        colors = [('01 Red.png', '#f02020', 0), ('02 Blue.png', '#2020f0', 2)]
        originals = {}
        with ZipFile(container, 'w') as archive:
            for name, color, _ in colors:
                asset = root / name
                command('convert', '-size', '144x96', f'xc:{color}', str(asset))
                archive.write(asset, name)
                originals[name] = hashlib.sha256(asset.read_bytes()).hexdigest()
        digest = hashlib.sha256(container.read_bytes()).hexdigest()
        navigate_to(folder)
        click(visible_file(container.name)[1], repeat=2)
        visible_file(colors[0][0])
        row['frames'] = []
        viewer = open_viewer(colors[0][0])
        caches = set()
        active_title = colors[0][0]
        try:
            for index, (name, _, channel) in enumerate(colors):
                if index:
                    key('Right')
                    active_title = name
                    viewer = media_window(name)
                pixels = rendered(viewer, f'MEDIA-11-frame-{index + 1}', channel)
                assert not control('Remove', role=pyatspi.ROLE_PUSH_BUTTON, dialog=name)[0].getState().contains(
                    pyatspi.STATE_ENABLED)
                cache, = scratch.glob('opencommander-media-*')
                temp_file, = cache.rglob(name)
                assert hashlib.sha256(temp_file.read_bytes()).hexdigest() == originals[name]
                assert cache not in caches and all(not removed.exists() for removed in caches)
                caches.add(cache)
                row['frames'].append(dict(name=name, screenshot_sha256=pixels, content_sha256=originals[name]))
        finally:
            dismiss(active_title)
        until('archive preview leaves no temporary media copies', lambda: not any(scratch.glob('opencommander-media-*')))
        assert hashlib.sha256(container.read_bytes()).hexdigest() == digest
        row['archive_sha256'] = digest

    record(report, 'MEDIA-03', formats)
    record(report, 'MEDIA-08', single_image)
    record(report, 'MEDIA-11', archive_images)


def favorite_settings(observation, favorite):
    original, renamed = 'Favorite original', 'Favorite renamed'
    click(control(original, role=pyatspi.ROLE_PUSH_BUTTON)[1])
    expect_path(favorite)
    before = manifest(favorite)
    key('ctrl+comma')
    until('settings window', lambda: window(r'^Settings / Locations$'))
    click(control(original, role=pyatspi.ROLE_TABLE_CELL)[1], repeat=2)
    replace_text(renamed)
    key('Return')
    _, cell = control(renamed, role=pyatspi.ROLE_TABLE_CELL)
    control(renamed, role=pyatspi.ROLE_PUSH_BUTTON)
    click(cell)
    key('space')
    until('favorite hidden from the main window', lambda: not matching(renamed, role=pyatspi.ROLE_PUSH_BUTTON))
    control(renamed, role=pyatspi.ROLE_TABLE_CELL)
    key('space')
    control(renamed, role=pyatspi.ROLE_PUSH_BUTTON)
    click(control('Remove shortcut only')[1])
    until('favorite removed from table and bar', lambda: not matching(renamed))
    click(control('Manage connections …')[1])
    until('connection settings', lambda: window(r'^Connections'))
    key('Escape')
    until('connection settings closed', lambda: not window(r'^Connections'))
    key('ctrl+comma')
    until('reopened location settings', lambda: window(r'^Settings / Locations$'))
    assert not matching(original) and not matching(renamed)
    click(control('Done')[1])
    expect_path(favorite)
    assert manifest(favorite) == before
    observation.update(original=original, renamed=renamed, hidden=True, shown_again=True,
                       removed_after_reopen=True, connections_opened=True, files_before=before,
                       files_after=manifest(favorite))


def verify_places(report, source, destination, profile, favorites, output, identifier):
    names = tuple(favorites)
    first, second, third, hidden = names
    evidence_files = dict(source=source, destination=destination, **favorites)
    dialog_title = 'Settings / Locations'

    def files():
        return {name: manifest(path) for name, path in evidence_files.items()}

    def toolbar_order():
        locations = [(area.x, name) for name in names
                     for _, area in matching(name, role=pyatspi.ROLE_PUSH_BUTTON)]
        return tuple(name for _, name in sorted(locations))

    def table_order():
        locations = [(area.y, name) for name in names
                     for _, area in matching(name, role=pyatspi.ROLE_TABLE_CELL, dialog=dialog_title)]
        return tuple(name for _, name in sorted(locations))

    def place_button(name):
        return control(name, role=pyatspi.ROLE_PUSH_BUTTON)[1]

    def place_row(name):
        return control(name, role=pyatspi.ROLE_TABLE_CELL, dialog=dialog_title)[1]

    def snapshot(window_id, name, *, native_drag=False):
        target = output / f'{name}.png'
        if native_drag:
            # Include the Qt drag window over the app. XGetImage of the
            # covered client alone can contain black pixels in that region.
            details = command('xwininfo', '-id', window_id)
            x, y, width, height = (int(re.search(rf'^\s*{label}:\s*(\d+)', details, re.MULTILINE)[1])
                                   for label in ('Absolute upper-left X', 'Absolute upper-left Y', 'Width', 'Height'))
            command('import', '-window', 'root', '-crop', f'{width}x{height}+{x}+{y}', '+repage', str(target))
        else:
            command('import', '-window', window_id, str(target))
        return hashlib.sha256(target.read_bytes()).hexdigest()

    def start_point(area):
        return (area.x + min(25, area.width // 2), area.y + 6)

    def target_point(area, before):
        return (area.x + (6 if before else area.width - 6), area.y + area.height // 2)

    def require_drag():
        until('an actual Xdnd selection', xdnd_owner, timeout=3)

    def preview_difference(first_image, second_image, region):
        info = command('xwininfo', '-id', identifier)
        x, y = (int(re.search(rf'Absolute upper-left {axis}:\s*(\d+)', info)[1]) for axis in ('X', 'Y'))
        left, top, width, height = region
        crop = f'{width}x{height}+{left - x}+{top - y}'
        def pixels(name):
            return subprocess.check_output(['convert', str(output / f'{name}.png'), '-crop', crop,
                                            '+repage', '-alpha', 'off', '-depth', '8', 'rgb:-'], timeout=8)
        before, after = pixels(first_image), pixels(second_image)
        assert len(before) == len(after) == width * height * 3
        return sum(before[i:i+3] != after[i:i+3] for i in range(0, len(before), 3))

    def ensure_no_file_mutation(original, history, active, finished):
        expect_path(source)
        expect_path(destination, 'right')
        assert files() == original
        assert saved_transfers(profile) == active and saved_transfers(profile, finished=True) == finished
        journal = profile / 'history.json'
        assert (journal.read_bytes() if journal.is_file() else None) == history

    def run_unchanged(operation):
        original = files()
        journal = profile / 'history.json'
        history = journal.read_bytes() if journal.is_file() else None
        active, finished = saved_transfers(profile), saved_transfers(profile, finished=True)
        operation(original)
        ensure_no_file_mutation(original, history, active, finished)

    def reject_file_and_cancel(observation):
        def verify(original):
            order = toolbar_order()
            assert order == (first, second, third)
            screenshots = {}
            file_row = visible_file('Copy regular.txt')[1]
            click(file_row)
            snapshot(identifier, 'PLACE-07-before')
            file_target = target_point(place_button(second), before=False)

            def file_preview():
                # Internal file drags use an in-window preview and never claim Xdnd.
                screenshots['file-refused'] = snapshot(identifier, 'PLACE-07-file-refused')
                assert not xdnd_owner()
                x, y = file_target
                changed = preview_difference('PLACE-07-before', 'PLACE-07-file-refused', (x + 14, y + 14, 300, 64))
                assert changed > 1500, 'The in-window file drag preview did not appear'
                observation['file_preview_changed_pixels'] = changed

            drag(start_point(file_row), file_target, inspect_target=file_preview)
            assert toolbar_order() == order
            place_target = target_point(place_button(third), before=False)
            def record_escape():
                screenshots['after-escape'] = snapshot(identifier, 'PLACE-07-after-escape', native_drag=True)
                x, y = place_target
                changed = preview_difference('PLACE-07-place-cancelled', 'PLACE-07-after-escape',
                                             (x - 38, y - 25, 120, 54))
                assert changed > 1500, 'Escape did not remove the native drag preview before mouse release'
                observation['escape_changed_pixels'] = changed

            drag(start_point(place_button(first)), place_target,
                 on_threshold=require_drag, cancel=True,
                 inspect_target=lambda: screenshots.update(
                     {'place-cancelled': snapshot(identifier, 'PLACE-07-place-cancelled', native_drag=True)}),
                 inspect_cancel=record_escape)
            assert toolbar_order() == order
            observation.update(order_before=order, order_after=toolbar_order(),
                               files_before=original, files_after=files(), screenshots=screenshots)

        run_unchanged(verify)

    def reorder_using_drag(observation):
        def verify(original):
            order = toolbar_order()
            assert order == (first, second, third)
            screenshots = {}
            for caption, anchor, before, expected in (
                ('left', first, True, (third, first, second)),
                ('right', second, False, order),
            ):
                drag(start_point(place_button(third)), target_point(place_button(anchor), before),
                     on_threshold=require_drag,
                     inspect_target=lambda: screenshots.update(
                         {caption: snapshot(identifier, f'PLACE-03-{caption}', native_drag=True)}))
                until(f'shortcut moves {caption}', lambda: toolbar_order() == expected)
            key('ctrl+comma')
            settings = until('settings window', lambda: window(r'^Settings / Locations$'))
            try:
                expected_before = (*order, hidden)
                until('the settings table exposes the shortcut rows in order', lambda: table_order() == expected_before)
                destination_row = place_row(first)
                drag(start_point(place_row(hidden)), (destination_row.x + 24, destination_row.y + 5),
                     on_threshold=require_drag, inspect_target=lambda: screenshots.update(
                         hidden_row=snapshot(settings, 'PLACE-03-hidden-row', native_drag=True)))
                ordered = (hidden, *order)
                until('the hidden place moved before the visible places', lambda: table_order() == ordered)
                assert toolbar_order() == order
                click(place_row(hidden))
                key('space')
                until('the revealed place appears in both lists first', lambda:
                      table_order() == toolbar_order() == ordered)
                screenshots['settings_order'] = snapshot(settings, 'PLACE-03-settings-order')
            finally:
                click(control('Done')[1])
                until('settings closed', lambda: not window(r'^Settings / Locations$'))
            screenshots['toolbar_order'] = snapshot(identifier, 'PLACE-03-toolbar-order')
            observation.update(order_before=order, order_after=toolbar_order(), settings_order=ordered,
                               files_before=original, files_after=files(), screenshots=screenshots)

        run_unchanged(verify)

    record(report, 'PLACE-07', reject_file_and_cancel)
    record(report, 'PLACE-03', reorder_using_drag)


def card_action(title, name, button, list_header):
    row_name = title + ' · ' + name
    _, header = control(list_header)
    geometry = command('xdotool', 'getwindowgeometry', '--shell', window(r'^OpenCommander'))
    values = dict(line.split('=', 1) for line in geometry.splitlines())
    top = header.y + header.height
    bottom = int(values['Y']) + int(values['HEIGHT'])

    def reveal():
        for _, row in matching(row_name):
            # The accessible row anchors the two controls on its right.
            offset = row.height // 3 if button == 'Info' else 2 * row.height // 3
            y = row.y + offset
            if top + 8 < y < bottom - 12:
                return row.x + row.width - 42, y
        mouse((header.x + header.width // 2, top + 52))
        command('xdotool', 'click', '5')
        return None

    return until(f'visible {button} action for {row_name}', reveal, timeout=5)


def trash_selected_history_card(observation, root, profile, output, main_window):
    group = root / 'Restore group'
    separate = root / 'Restore separate'
    group.mkdir()
    separate.mkdir()
    for path in (group / 'Restore alpha.txt', group / 'Restore bravo.txt', separate / 'Keep in trash.txt'):
        path.write_bytes(path.name.encode())
    group_before, other_before = manifest(group), manifest(separate)

    def remove(directory, name):
        navigate_to(directory)
        click(visible_file(name)[1])
        key('ctrl+a')
        key('Delete')
        until('remove confirmation', lambda: window('^Remove$'))
        click(control('Yes')[1])
        until('files in private recovery', lambda: not any(path.is_file() for path in directory.iterdir()))
        control('Completed')

    remove(group, 'Restore alpha.txt')
    remove(separate, 'Keep in trash.txt')
    click(control('Trash', role=pyatspi.ROLE_PUSH_BUTTON)[1])
    hint = 'Use Undo to restore removed files. The original drive must be connected.'
    button = card_action('OpenCommander trash', 'Restore alpha.txt', 'Undo', hint)
    capture = output / 'TRASH-04-before.png'
    command('import', '-window', main_window, str(capture))
    mouse(button)
    command('xdotool', 'click', '1')
    until('group restored by its card', lambda: all((group / name).is_file() for name in group_before))
    assert {name: hash for name, hash in manifest(group).items() if hash != 'directory'} == group_before
    assert not (separate / 'Keep in trash.txt').exists()
    def remaining():
        data = json.loads((profile / 'history.json').read_text())['history']
        entries = [entry for action in data if action['label'] == 'trash' for entry in action['records']]
        return entries[0] if [entry['source'] for entry in entries] == [str(separate / 'Keep in trash.txt')] else None

    still_removed = until('unrelated history operation remains', remaining)
    assert hashlib.sha256(Path(still_removed['destination']).read_bytes()).hexdigest() == other_before['Keep in trash.txt']
    observation.update(group_before=group_before, group_after=manifest(group), unrelated_recovery=other_before,
                       used_card=True, screenshot_sha256=hashlib.sha256(capture.read_bytes()).hexdigest())
    show_full_history()
    assert not matching(hint)
    observation['full_history_reopened'] = True


def show_full_history():
    if not matching('History −'):
        click(control('History +')[1])
    toggle = matching('Show history')
    if toggle:
        click(toggle[0][1])
    control('OpenCommander trash')


def history_image_operation(observation, root, profile, output, main_window):
    source, destination = root / 'History source', root / 'History target'
    source.mkdir()
    destination.mkdir()
    photo, text = 'History portrait.png', 'Moved later.txt'
    command('convert', '-size', '100x80', 'xc:#c020d0', str(source / photo))
    (source / text).write_bytes(b'newer and independent file operation\n')
    original = manifest(source)
    navigate_to(source)
    navigate_to(destination, 'right')
    for name, action in ((photo, 'F5'), (text, 'F6')):
        click(visible_file(name)[1])
        key(action)
        until(f'published {name}', lambda: manifest(destination).get(name) == original[name])
    until('newer file removed from its source', lambda: not (source / text).exists())

    def photo_record():
        data = json.loads((profile / 'history.json').read_text())['history']
        return next((op for op in data if op['label'] == 'copy' and any(
            r['source'] == str(source / photo) and r['destination'] == str(destination / photo)
            for r in op['records'])), None)

    operation = until('record of the older image copy', photo_record)
    show_full_history()
    details_button = card_action('Copy', photo, 'Info', 'OpenCommander trash')
    screenshot = output / 'TRASH-08-history.png'

    def shows_thumbnail():
        command('import', '-window', main_window, str(screenshot))
        colors = command('convert', str(screenshot), '-format', '%c', 'histogram:info:-')
        return '#C020D0' in colors.upper()

    until('image thumbnail rendered in the history card', shows_thumbnail)
    mouse(details_button)
    command('xdotool', 'click', '1')
    info_window = until('older Copy details window', lambda: window('^Copy$'))
    timestamp = datetime.fromtimestamp(operation['time']).strftime('%Y-%m-%d · %H:%M:%S')

    def visible_details():
        for dialog, _ in matching('Copy', role=pyatspi.ROLE_DIALOG):
            for node in nodes(dialog):
                try:
                    if not node.getState().contains(pyatspi.STATE_SHOWING):
                        continue
                    contents = node.queryText().getText(0, -1)
                    if all(value in contents for value in (timestamp, str(source / photo), str(destination / photo))):
                        return contents
                except (GLib.Error, LookupError, RuntimeError, NotImplementedError):
                    continue
        return None

    details = until('timestamp and exact source and destination in history details', visible_details)
    detail_screenshot = output / 'TRASH-08-details.png'
    command('import', '-window', info_window, str(detail_screenshot))
    key('Escape')
    until('history details closed', lambda: not window('^Copy$'))
    mouse(card_action('Copy', photo, 'Undo', 'OpenCommander trash'))
    command('xdotool', 'click', '1')
    until('older copy undone', lambda: not (destination / photo).exists())
    assert manifest(source).get(photo) == original[photo]
    assert manifest(destination).get(text) == original[text] and not (source / text).exists()
    observation.update(history_text=details, source_before=original, source_after=manifest(source),
                       destination_after=manifest(destination),
                       history_sha256=hashlib.sha256(screenshot.read_bytes()).hexdigest(),
                       details_sha256=hashlib.sha256(detail_screenshot.read_bytes()).hexdigest())


def exercise(program, output, report, *, volume=None, drag_modes=False, places=False, path_guards=False, media=False):
    with tempfile.TemporaryDirectory(prefix='OpenCommander local X11 ') as tmp, ExitStack() as stack:
        root = Path(tmp)
        profile, source, destination = (root / name for name in ('profile', 'Source', 'Destination'))
        for path in (profile, source, destination):
            path.mkdir()
        launch_target = root / 'Grüße & test $()'
        launch_target.mkdir()
        favorite = root / 'Favorite folder'
        favorite.mkdir()
        (favorite / 'Preserve.txt').write_bytes(b'favorite contents stay on disk\n')
        favorites = {}
        if places:
            favorites = {name: root / name for name in ('Place A', 'Place B', 'Place C', 'Place hidden')}
            for name, path in favorites.items():
                path.mkdir()
                (path / 'Keep.txt').write_bytes(name.encode())
        locations = [dict(name='Favorite original', path=str(favorite), enabled=True, custom=True)] + [
            dict(name=name, path=str(path), enabled=name != 'Place hidden', custom=True)
            for name, path in favorites.items()]
        quoted = json.dumps(locations).replace('"', r'\"')
        order = json.dumps(['path:' + str(path) for path in favorites.values()]).replace('"', r'\"')
        (profile / 'settings.ini').write_text(
            f'[General]\ndefault_manager_prompted=true\nlanguage=en\nhidden=false\n'
            f'locations="{quoted}"\nplace_order="{order}"\n',
            encoding='utf-8')
        for name in ('Copy folder/empty', 'Move folder/empty', 'Cross mount folder/empty',
                     'Nav-A/Nav-B/Nav-C', 'Nav-A/Nav-New'):
            (source / name).mkdir(parents=True)
        for name in ('Copy regular.txt', 'Copy folder/Grüße.txt', 'Move regular.txt',
                     'Move folder/Grüße.txt', '.hidden fixture.txt',
                     'Cross mount file.txt', 'Cross mount folder/Grüße.txt'):
            (source / name).write_bytes(f'Fixture for {name}\n'.encode())
        env = dict(os.environ, QT_QPA_PLATFORM='xcb', QT_LINUX_ACCESSIBILITY_ALWAYS_ON='1', LANG='C.UTF-8')
        scratch = root / 'App temporary files'
        if media:
            scratch.mkdir()
            env['TMPDIR'] = str(scratch)
        start(stack, ['openbox'], env, output / 'openbox.log')
        until('Openbox', lambda: '_NET_SUPPORTING_WM_CHECK(WINDOW)' in
              command('xprop', '-root', '_NET_SUPPORTING_WM_CHECK', check=False))
        start(stack, [program, '--state-dir', profile, '--left', source, '--right', destination],
              env, output / 'opencommander.log')
        identifier = until('OpenCommander window', lambda: window(r'^OpenCommander'))
        place(identifier, 8, 34, 1420, 842)
        command('xdotool', 'windowactivate', '--sync', identifier)
        expect_path(source)
        expect_path(destination, 'right')
        try:
            if volume is not None:
                record(report, 'FILE-11', lambda row: copy_failures(row, root, profile, output, identifier, volume))
                return
            if drag_modes:
                record(report, 'FILE-03', lambda row: local_drag_modes(row, root, profile, output, identifier))
                return
            if places:
                verify_places(report, source, destination, profile, favorites, output, identifier)
                return
            if path_guards:
                record(report, 'FILE-09', lambda row: recursive_target_guards(row, root, profile, output, identifier))
                return
            if media:
                verify_media_cases(report, root, output, identifier, scratch)
                return
            record(report, 'FILE-01', lambda row:
                   hotkey_transfer(row, source, destination, profile, ('Copy folder', 'Copy regular.txt'), False, output))
            record(report, 'FILE-04/F6', lambda row:
                   hotkey_transfer(row, source, destination, profile, ('Move folder', 'Move regular.txt'), True, output))
            record(report, 'NAV-03', lambda row: parent_navigation(row, source, source / 'Nav-A'))
            record(report, 'NAV-04', lambda row: history_navigation(row, source))
            record(report, 'NAV-08', lambda row: hidden_refresh(row, source, source / '.hidden fixture.txt'))
            record(report, 'START-06', lambda row: launch_folder(row, program, profile, env, source, launch_target))

            def cross_filesystem_move(row):
                with tempfile.TemporaryDirectory(prefix='OpenCommander-target-', dir='/dev/shm') as cross:
                    cross = Path(cross)
                    row['source_device'], row['destination_device'] = source.stat().st_dev, cross.stat().st_dev
                    assert row['source_device'] != row['destination_device']
                    navigate_to(cross, 'right')
                    hotkey_transfer(row, source, cross, profile,
                                    ('Cross mount folder', 'Cross mount file.txt'), True, output)

            record(report, 'FILE-02 cross filesystem', cross_filesystem_move)
            record(report, 'NAV-01', lambda row: independent_panes(row, root))
            record(report, 'NAV-06', lambda row: sort_and_filter(row, root))
            record(report, 'NAV-07', lambda row: select_filtered(row, root))
            record(report, 'FILE-08', lambda row: rename_and_create(row, root))
            record(report, 'TRASH-01', lambda row: recoverable_removal(row, root, profile))
            record(report, 'MEDIA-01', lambda row: jpeg_preview(row, root, output, identifier))
            record(report, 'PLACE-08', lambda row: favorite_settings(row, favorite))
            record(report, 'TRASH-04', lambda row: trash_selected_history_card(row, root, profile, output, identifier))
            record(report, 'TRASH-08', lambda row: history_image_operation(row, root, profile, output, identifier))
            record(report, 'ARCH-04', lambda row: archive_extraction_conflict(row, root, profile))
        finally:
            capture = output / 'opencommander-window.png'
            command('import', '-window', identifier, str(capture), check=False)
            if capture.is_file():
                report['app_screenshot_sha256'] = hashlib.sha256(capture.read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('archive', type=Path)
    parser.add_argument('program', type=Path)
    parser.add_argument('output', type=Path)
    focused = parser.add_mutually_exclusive_group()
    focused.add_argument('--volume', type=Path)
    focused.add_argument('--drag-modes', action='store_true')
    focused.add_argument('--places', action='store_true')
    focused.add_argument('--path-guards', action='store_true')
    focused.add_argument('--media', action='store_true')
    args = parser.parse_args()
    archive, program, output = (value.resolve() for value in (args.archive, args.program, args.output))
    output.mkdir(parents=True, exist_ok=True)
    with archive.open('rb') as stream:
        digest = hashlib.file_digest(stream, 'sha256').hexdigest()
    revision = json.loads(program.with_name('SOURCE-REVISION.json').read_text(encoding='utf-8'))
    report = {'commit': revision['commit'], 'package_sha256': digest, 'display': 'X11 (Xvfb + Openbox)',
              'result': 'failed', 'cases': []}
    try:
        exercise(program, output, report, volume=args.volume.resolve() if args.volume else None,
                 drag_modes=args.drag_modes, places=args.places, path_guards=args.path_guards, media=args.media)
        if report['cases'] and all(case['result'] == 'passed' for case in report['cases']):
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
