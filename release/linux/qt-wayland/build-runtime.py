"""Build the pinned Wayland runtime used by the portable Linux package."""

import argparse
from hashlib import file_digest
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile


def sha256(path):
    with path.open('rb') as stream:
        return file_digest(stream, 'sha256').hexdigest()


def dependency_environment(sysroot):
    env = os.environ.copy()
    if sysroot is None:
        return env
    multiarch = subprocess.check_output(['cc', '-print-multiarch'], text=True).strip()
    prefix = sysroot / 'usr'
    library = prefix / 'lib' / multiarch
    include = prefix / 'include'
    env['PATH'] = os.pathsep.join((str(prefix / 'bin'), env['PATH']))
    for name, paths in {
        'LD_LIBRARY_PATH': [library],
        'LIBRARY_PATH': [library],
        'CPATH': [include, include / 'libdrm'],
        'PKG_CONFIG_PATH': [library / 'pkgconfig', prefix / 'share/pkgconfig'],
    }.items():
        entries = [str(path) for path in paths]
        if env.get(name):
            entries.append(env[name])
        env[name] = os.pathsep.join(entries)
    return env


def runpath(path):
    output = subprocess.check_output(['readelf', '-d', path], text=True)
    match = re.search(r'\(RUNPATH\).*\[([^\]]+)\]', output)
    if not match:
        raise SystemExit(f'The Qt module has no RUNPATH: {path.name}')
    return match[1]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('archive', type=Path, help='Pinned QtBase source archive')
    parser.add_argument('work', type=Path, help='Private scratch directory holding the Qt source and build')
    parser.add_argument('pyside_qt', type=Path, help='Qt directory from the pinned PySide6 wheel or original bundle')
    parser.add_argument('runtime', type=Path, help='New runtime output directory')
    parser.add_argument('--sysroot', type=Path, help='Optional private prefix containing Ubuntu build dependencies')
    parser.add_argument('--jobs', type=int, default=3)
    args = parser.parse_args()
    runtime = args.runtime.resolve()
    if runtime.exists():
        raise SystemExit('Choose a new runtime output directory.')

    recipe_dir = Path(__file__).resolve().parent
    recipe = recipe_dir / 'runtime-source-manifest.json'
    spec = json.loads(recipe.read_text())
    if sha256(args.archive) != spec['official_source_sha256']:
        raise SystemExit('QtBase archive checksum mismatch.')
    for patch in spec['ordered_patches']:
        if sha256(recipe_dir / patch['file']) != patch['sha256']:
            raise SystemExit(f'Patch checksum mismatch: {patch["file"]}')
    work = args.work.resolve()
    work.mkdir(parents=True, exist_ok=True)
    source = work / f'qtbase-everywhere-src-{spec["version"]}'
    if not source.exists():
        subprocess.run(['tar', '-xJf', args.archive.resolve(), '-C', work], check=True)
        for patch in spec['ordered_patches']:
            subprocess.run(['patch', '--batch', '--fuzz=0', '-p1', '-i', recipe_dir / patch['file']],
                           cwd=source, check=True)
    if any(sha256(source/name) != expected for name, expected in spec['verified_patched_source_sha256'].items()):
        raise SystemExit('The source directory does not contain the pinned patched Qt files.')

    build = work / 'qtbase-build'
    sysroot = args.sysroot.resolve() if args.sysroot else None
    env = dependency_environment(sysroot)
    flags = dict(spec['target_build_options'], CMAKE_BUILD_TYPE='Release', QT_BUILD_EXAMPLES='OFF',
                 QT_BUILD_TESTS='OFF', QT_FEATURE_wayland_server='OFF', QT_FEATURE_xcb='OFF',
                 QT_FEATURE_icu='OFF', BUILD_WITH_PCH='OFF', QT_BUILD_PCH='OFF',
                 CMAKE_INSTALL_PREFIX=str(work/'prototype'))
    if sysroot:
        flags['CMAKE_PREFIX_PATH'] = str(sysroot/'usr')
    subprocess.run(['cmake','-S',source,'-B',build,'-GNinja',*(f'-D{k}={v}' for k,v in flags.items())],
                   env=env, check=True)
    cache = (build/'CMakeCache.txt').read_text().splitlines()
    if 'QT_FEATURE_fontconfig:INTERNAL=ON' not in cache:
        raise SystemExit('The Wayland runtime requires Qt fontconfig support.')
    subprocess.run(['cmake','--build',build,'--parallel',str(args.jobs),'--target',*spec['targets']],
                   env=env, check=True)

    targets = {
        'lib/libQt6WaylandClient.so.6': f'lib/libQt6WaylandClient.so.{spec["version"]}',
        'plugins/platforms/libqwayland.so': 'plugins/platforms/libqwayland.so',
        'plugins/wayland-shell-integration/libxdg-shell.so': 'plugins/wayland-shell-integration/libxdg-shell.so',
    }
    with tempfile.TemporaryDirectory(prefix='.oc-qt-wayland-',dir=runtime.parent) as scratch:
        staging = Path(scratch)/'runtime'
        cmake = Path(scratch)/'rpath.cmake'
        cmake.write_text('file(RPATH_CHANGE FILE "${MODULE}" OLD_RPATH "${BEFORE}" NEW_RPATH "${AFTER}")\n')
        modules = {}
        for name, built_name in targets.items():
            stock, built, output = args.pyside_qt/name, build/built_name, staging/name
            output.parent.mkdir(parents=True,exist_ok=True)
            shutil.copy2(built,output)
            destination_path = runpath(stock)
            subprocess.run(['cmake',f'-DMODULE={output}',f'-DBEFORE={runpath(built)}',
                            f'-DAFTER={destination_path}','-P',cmake],env=env,check=True)
            if runpath(output) != destination_path:
                raise SystemExit(f'Runtime path mismatch for {name}.')
            modules[name] = dict(original_sha256=sha256(stock),build_sha256=sha256(built),
                                 overlay_sha256=sha256(output))
        manifest = dict(qt_version=spec['version'],source_manifest_sha256=sha256(recipe),
                        changed_qt_libraries=modules)
        (staging/'manifest.json').write_text(json.dumps(manifest,indent=2)+'\n')
        staging.rename(runtime)


if __name__ == '__main__':
    main()
