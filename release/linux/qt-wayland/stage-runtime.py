"""Add a checksum-verified Qt Wayland runtime to the portable Linux build."""

import argparse
from hashlib import file_digest
import json
from pathlib import Path
import shutil


MEMBERS = (
    'lib/libQt6WaylandClient.so.6',
    'plugins/platforms/libqwayland.so',
    'plugins/wayland-shell-integration/libxdg-shell.so',
)


def sha256(path):
    with path.open('rb') as stream:
        return file_digest(stream, 'sha256').hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('bundle', type=Path)
    parser.add_argument('runtime', type=Path, help='Verified runtime directory with manifest and Qt modules')
    args = parser.parse_args()
    manifest_path = args.runtime / 'manifest.json'
    manifest = json.loads(manifest_path.read_text())
    recipe_dir = Path(__file__).resolve().parent
    source_manifest = recipe_dir / 'runtime-source-manifest.json'
    if manifest['source_manifest_sha256'] != sha256(source_manifest):
        raise SystemExit('The runtime does not match the Qt source recipe for this build.')
    modules = manifest['changed_qt_libraries']
    if set(modules) != set(MEMBERS):
        raise SystemExit('The runtime manifest must list all three Wayland modules.')

    qt = args.bundle / '_internal/PySide6/Qt'
    for name in MEMBERS:
        built = args.runtime / name
        bundled = qt / name
        pins = modules[name]
        if built.is_symlink() or not built.is_file() or sha256(built) != pins['overlay_sha256']:
            raise SystemExit(f'Wayland runtime checksum mismatch for {name}.')
        if not bundled.is_file() or sha256(bundled) != pins['original_sha256']:
            raise SystemExit(f'PySide6 package checksum mismatch for {name}.')

    for name in MEMBERS:
        bundled = qt / name
        if bundled.is_symlink():
            bundled.unlink()
        shutil.copy2(args.runtime / name, bundled)
    docs = args.bundle / 'docs/qt-wayland'
    docs.mkdir()
    shutil.copy2(manifest_path, docs / 'runtime-manifest.json')
    shutil.copy2(source_manifest, docs)
    for patch in json.loads(source_manifest.read_text())['ordered_patches']:
        shutil.copy2(recipe_dir / patch['file'], docs)


if __name__ == '__main__':
    main()
