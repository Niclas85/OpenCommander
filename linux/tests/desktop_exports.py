"""Check actual Linux desktop drags from the packaged application's archives and file list."""

import hashlib
import io
import json
import os
import re
import subprocess
import sys
import tarfile
import tempfile
import time
import traceback
from contextlib import ExitStack
from pathlib import Path
from zipfile import ZipFile

import pyatspi

from desktop_acceptance import click, key, manifest, record, verify_copy_undo
from desktop_drag import bounds, command, drag, mouse, place, point, start, until, visible_components, window, xdnd_owner


APPLICATION = 'opencommander'
ARCHIVED_FILE = '  Grüße %.txt'
ARCHIVED_FOLDER = 'Photos.2026'
MEMBERS = {
    f'Nested/{ARCHIVED_FILE}': b'archived file to drag\n',
    f'Nested/{ARCHIVED_FOLDER}/Proof.txt': b'nested archived file\n',
    'Unselected.txt': b'do not export this member\n',
}


def build_archive(path, members):
    if path.suffix == '.zip':
        with ZipFile(path, 'w') as archive:
            for name, data in members.items():
                archive.writestr(name, data)
    else:
        with tarfile.open(path, 'w') as archive:
            for name, data in members.items():
                info = tarfile.TarInfo(name)
                info.size = len(data)
                archive.addfile(info, io.BytesIO(data))


def archive_row(name):
    return bounds(APPLICATION, name, role=pyatspi.ROLE_TABLE_CELL)


def row_point(name):
    area = archive_row(name)
    return area.x + min(24, area.width // 2), area.y + area.height // 2


def open_nested(identifier, archive):
    command('xdotool', 'windowactivate', '--sync', identifier)
    click(archive_row(archive.name), repeat=2)
    click(archive_row('Nested'), repeat=2)
    archive_row(ARCHIVED_FOLDER)
    archive_row(ARCHIVED_FILE)


def select_all_members(identifier):
    command('xdotool', 'windowactivate', '--sync', identifier)
    click(archive_row(ARCHIVED_FOLDER))
    key('ctrl+a')
    # Keep the selecting click separate from the physical press of the drag.
    time.sleep(0.55)
    return row_point(ARCHIVED_FOLDER)


def archive_destination(before, name=ARCHIVED_FILE):
    return before | {
        name: hashlib.sha256(MEMBERS[f'Nested/{ARCHIVED_FILE}']).hexdigest(),
        ARCHIVED_FOLDER: 'directory',
        f'{ARCHIVED_FOLDER}/Proof.txt': hashlib.sha256(MEMBERS[f'Nested/{ARCHIVED_FOLDER}/Proof.txt']).hexdigest(),
    }


def archive_transfer(row, source, destination, expected, gesture, *, undo=False):
    row.update(source_before=manifest(source), destination_before=manifest(destination))
    try:
        gesture()
        until('exported archive contents match the selection', lambda: manifest(destination) == expected)
        row['destination_after_drop'] = manifest(destination)
        if undo:
            key('ctrl+z')
            row['undo_recovery'] = verify_copy_undo(destination, row['destination_before'], expected)
            row['destination_after_undo'] = manifest(destination)
        assert manifest(source) == row['source_before']
    finally:
        row.update(source_after=manifest(source), destination_final=manifest(destination))


def tree_target():
    trees = until('both folder trees visible', lambda:
                  rows if len(rows := list(visible_components(APPLICATION, role=pyatspi.ROLE_TREE))) >= 2 else None)
    tree = max(trees, key=lambda area: area.x)

    def inside_viewport():
        for area in visible_components(APPLICATION, name='Tree Destination'):
            middle = area.y + area.height // 2
            if (tree.x <= area.x < tree.x + tree.width - 20 and
                    tree.y <= middle < tree.y + tree.height - 20):
                return min(area.x + min(12, area.width // 2), tree.x + tree.width - 20), middle
        return None

    mouse((tree.x + tree.width // 2, tree.y + tree.height // 2))
    for _ in range(10):
        if target := inside_viewport():
            return target
        command('xdotool', 'click', '5')
        time.sleep(0.12)
    raise AssertionError('Tree Destination did not scroll into the right tree viewport')


def archive_scenario(stack, env, output, report, root, identifier, profile, left, right, extension):
    thunar = root / 'Thunar Exports'
    thunar.mkdir()
    start(stack, ['thunar', thunar], env, output / 'thunar.log')
    external = until('Thunar export destination', lambda: window(r'^Thunar Exports'))
    place(external, 1166, 42, 430, 750)
    command('xdotool', 'windowactivate', '--sync', external)
    key('ctrl+1')
    view = bounds('thunar', 'Icon view')
    external_point = view.x + view.width // 2, view.y + view.height * 3 // 4

    archive = left / f'Members.{extension}'
    build_archive(archive, MEMBERS)
    (right / ARCHIVED_FILE).write_bytes(b'existing contents, keep intact\n')
    (right / 'Keep in destination.txt').write_bytes(b'leave this file alone\n')
    tree = right / 'Tree Destination'
    tree.mkdir()
    branch = right / 'Visit first'
    branch.mkdir()
    (branch / 'Inside.txt').write_bytes(b'tree navigation fixture\n')
    command('xdotool', 'windowactivate', '--sync', identifier)
    click(archive_row(branch.name), repeat=2)
    archive_row('Inside.txt')
    key('alt+Up')
    archive_row('Keep in destination.txt')
    open_nested(identifier, archive)

    record(report, f'ARCH-09 {extension}: file list conflict and undo', lambda row: archive_transfer(
        row, left, right, archive_destination(manifest(right), f'{Path(ARCHIVED_FILE).stem} (2).txt'),
        lambda: drag(select_all_members(identifier), point(APPLICATION, 'Keep in destination.txt'), 'Shift_L'),
        undo=True))

    def drag_to_tree():
        source_point = select_all_members(identifier)
        target = tree_target()
        drag(source_point, target, 'Control_L', inspect_target=lambda:
             command('import', '-window', identifier, str(output / 'tree-target-drag.png')))

    record(report, f'ARCH-09 {extension}: tree target and undo', lambda row: archive_transfer(
        row, left, tree, archive_destination(manifest(tree)), drag_to_tree, undo=True))
    record(report, f'ARCH-09 {extension}: native export to Thunar', lambda row: archive_transfer(
        row, left, thunar, archive_destination(manifest(thunar)),
        lambda: drag(select_all_members(identifier), external_point, 'Control_L', inspect_target=lambda:
                     until('native archive drag selected by X11', xdnd_owner))))

    def changed_archive(row):
        replacement = root / ('Replacement.' + extension)
        build_archive(replacement, {f'Nested/{ARCHIVED_FOLDER}/Proof.txt': b'new container contents\n'})
        row.update(original_archive=manifest(left), target_before=manifest(right))
        expected = hashlib.sha256(replacement.read_bytes()).hexdigest()
        drag(select_all_members(identifier), point(APPLICATION, 'Keep in destination.txt'), 'Control_L',
             on_threshold=lambda: os.replace(replacement, archive))
        bounds(APPLICATION, 'Archiv wurde geändert. Ansicht neu laden. / Archive changed. Reload the folder.')
        row.update(replacement_archive=manifest(left), target_after=manifest(right))
        assert manifest(right) == row['target_before']
        assert manifest(left) == row['original_archive'] | {archive.name: expected}

    record(report, f'ARCH-09 {extension}: archive replaced during drag', changed_archive)

    def release_during_preparation(row):
        collection = left / f'Preparation.{extension}'
        # Several small files make staging observable with minimal I/O.
        build_archive(collection, {f'Collection/Part {index:03d}.txt': b'cancelled archive export\n'
                                   for index in range(256)})
        click(archive_row(ARCHIVED_FOLDER))
        key('alt+Up')
        archive_row('Nested')
        key('alt+Up')
        click(archive_row(collection.name), repeat=2)
        source = row_point('Collection')
        cache = profile / 'archive-exports'
        before_cache = set(cache.glob('export-*'))
        row.update(source_before=manifest(left), destination_before=manifest(thunar))
        mouse(source)
        command('xdotool', 'mousedown', '1')
        try:
            mouse((source[0], source[1] + 14))
            time.sleep(0.1)
            command('xdotool', 'mousemove', str(external_point[0]), str(external_point[1]), 'mouseup', '1')
        finally:
            command('xdotool', 'mouseup', '1')
        bounds(APPLICATION, 'Transfer cancelled.')
        until('cancelled archive export staging cleaned', lambda: set(cache.glob('export-*')) == before_cache)
        assert manifest(left) == row['source_before'] and manifest(thunar) == row['destination_before']
        row.update(source_after=manifest(left), destination_after=manifest(thunar))

    record(report, f'ARCH-09 {extension}: release during external preparation', release_during_preparation)


def viewer_scenario(stack, env, output, report, root, identifier, left):
    external = root / 'Viewer'
    external.mkdir()
    original = external / 'Viewer original.png'
    export = left / 'Dragged image.png'
    command('convert', '-size', '104x82', 'xc:#2353cd', str(original))
    command('convert', '-size', '104x82', 'xc:#15a781', str(export))
    # Ristretto opens a modal warning on the first image when the
    # desktop thumbnailing service is missing.
    report['thumbnailer_activation'] = command(
        'gdbus', 'call', '--session', '--dest', 'org.freedesktop.DBus', '--object-path', '/org/freedesktop/DBus',
        '--method', 'org.freedesktop.DBus.StartServiceByName', 'org.freedesktop.thumbnails.Thumbnailer1', '0')
    start(stack, ['ristretto', original], env, output / 'ristretto.log')

    def managed_viewer():
        clients = command('xprop', '-root', '_NET_CLIENT_LIST')
        managed = {int(value, 16) for value in re.findall(r'0x[0-9a-fA-F]+', clients)}
        candidates = command('xdotool', 'search', '--onlyvisible', '--class', 'ristretto', check=False)
        return next((value for value in candidates.splitlines() if int(value) in managed), None)

    viewer = until('managed Ristretto window', managed_viewer)
    place(identifier, 8, 42, 964, 750)
    viewer_xid = hex(int(viewer))
    command('wmctrl', '-ir', viewer_xid, '-b', 'remove,fullscreen,maximized_vert')
    command('wmctrl', '-ir', viewer_xid, '-b', 'remove,maximized_horz')
    command('wmctrl', '-ir', viewer_xid, '-e', '0,995,42,580,710')

    def geometry(window_id):
        coordinates = command('xwininfo', '-id', window_id)
        return tuple(int(re.search(rf'{label}:\s*(-?\d+)', coordinates)[1])
                     for label in ('Absolute upper-left X', 'Absolute upper-left Y', 'Width', 'Height'))

    commander_left, _, commander_width, _ = geometry(identifier)

    def viewer_point():
        left, top, width, height = geometry(viewer)
        # Some window managers retain a larger GTK minimum size. The
        # uncovered portion is an equally valid image drop target.
        start = max(commander_left + commander_width + 20, left + 24)
        end = min(left + width - 24, 1630)
        y = top + height // 2
        return (start + (end - start) // 2, y) if end - start >= 60 and 100 < y < 860 else None

    try:
        until('Ristretto image area visible beside OpenCommander', viewer_point)
    finally:
        report['viewer_geometry'] = geometry(viewer)
        report['opencommander_geometry'] = geometry(identifier)
        report['viewer_title'] = command('xdotool', 'getwindowname', viewer, check=False)

    def rendered_image(colour, window_id):
        scratch = root / 'viewer-check.png'
        command('import', '-window', window_id, str(scratch))
        width = int(command('identify', '-format', '%w', str(scratch)))
        rgb = subprocess.run(['convert', scratch, '-alpha', 'off', '-depth', '8', 'rgb:-'],
                             check=True, capture_output=True, timeout=8).stdout
        probe = bytes.fromhex(colour)
        pixels = [offset // 3 for offset in range(0, len(rgb), 3) if rgb[offset:offset + 3] == probe]
        if len(pixels) < 1000:
            return None
        xs, ys = zip(*((index % width, index // width) for index in pixels))
        return len(pixels), ((min(xs) + max(xs)) // 2, (min(ys) + max(ys)) // 2)

    def open_in_viewer(row):
        row.update(source_before=manifest(left), viewer_folder_before=manifest(external))
        count, image_center = until('Ristretto rendered the original image', lambda: rendered_image('2353CD', viewer))
        row['original_colour_pixels'] = count
        x, y, _, _ = geometry(viewer)
        target = x + image_center[0], y + image_center[1]
        assert commander_left + commander_width <= target[0] < 1640 and 0 <= target[1] < 900
        row['image_target'] = target
        command('xdotool', 'windowactivate', '--sync', identifier)
        drag(row_point(export.name), target)

        def dropped_image():
            opened = window(r'^Dragged image\.png')
            return rendered_image('15A781', opened) if opened else None

        try:
            row['rendered_colour_pixels'], _ = until('Ristretto rendered the dropped image', dropped_image)
        finally:
            row['desktop_windows_after_drop'] = command('wmctrl', '-lpG', check=False)
        assert manifest(left) == row['source_before'] and manifest(external) == row['viewer_folder_before']
        row.update(source_after=manifest(left), viewer_folder_after=manifest(external))

    record(report, 'FILE-13: OpenCommander → Ristretto', open_in_viewer)


def exercise(program, output, report, scenario):
    with tempfile.TemporaryDirectory(prefix='OpenCommander exports ') as folder, ExitStack() as stack:
        root = Path(folder)
        profile, left, right = (root / name for name in ('profile', 'Source', 'Destination'))
        for directory in (profile, left, right):
            directory.mkdir()
        (profile / 'settings.ini').write_text('[General]\ndefault_manager_prompted=true\n', encoding='utf-8')
        env = dict(os.environ, QT_QPA_PLATFORM='xcb', QT_LINUX_ACCESSIBILITY_ALWAYS_ON='1',
                   QT_LOGGING_RULES='qt.qpa.xdnd.debug=true', LANG='C.UTF-8')
        start(stack, ['openbox'], env, output / 'openbox.log')
        until('Openbox', lambda: '_NET_SUPPORTING_WM_CHECK(WINDOW)' in
              command('xprop', '-root', '_NET_SUPPORTING_WM_CHECK', check=False))
        start(stack, [program, '--state-dir', profile, '--left', left, '--right', right],
              env, output / 'opencommander.log')
        identifier = until('OpenCommander window', lambda: window(r'^OpenCommander'))
        place(identifier, 8, 42, 1140, 750)
        try:
            if scenario == 'viewer':
                viewer_scenario(stack, env, output, report, root, identifier, left)
            else:
                archive_scenario(stack, env, output, report, root, identifier, profile, left, right, scenario)
        finally:
            screenshot = output / 'opencommander-window.png'
            command('import', '-window', identifier, str(screenshot), check=False)
            if screenshot.is_file():
                report['app_screenshot_sha256'] = hashlib.sha256(screenshot.read_bytes()).hexdigest()


def main():
    archive, program, output = (Path(value).resolve() for value in sys.argv[1:4])
    scenario = sys.argv[4]
    if scenario not in ('zip', 'tar', 'viewer'):
        raise ValueError(f'Unknown desktop export scenario {scenario}')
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
        (output / 'desktop-exports.json').write_text(json.dumps(report, ensure_ascii=False, indent=2) + '\n',
                                                   encoding='utf-8')
    return int(report['result'] != 'passed')


if __name__ == '__main__':
    raise SystemExit(main())
