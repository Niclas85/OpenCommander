import hashlib
import io
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import tarfile

import pytest


@pytest.mark.skipif(os.name == 'nt', reason='Linux build uses a POSIX shell and tools')
@pytest.mark.parametrize(('clients', 'qt_platform', 'actual_platform', 'exposed'), [
    ((), 'offscreen', 'offscreen', True),
    (('google',), 'offscreen', 'offscreen', True),
    (('onedrive',), 'offscreen', 'offscreen', True),
    (('dropbox',), 'offscreen', 'offscreen', True),
    (('google', 'onedrive', 'dropbox'), 'xcb', 'xcb', True),
    ((), 'xcb', 'offscreen', True),
    ((), 'xcb', 'xcb', False),
])
def test_linux_build_preserves_pinned_sources_when_embedding_oauth(
        tmp_path, clients, qt_platform, actual_platform, exposed):
    project = Path(__file__).resolve().parents[2]
    checkout = tmp_path / 'build checkout'
    linux = checkout / 'linux'
    sources = linux / 'opencommander'
    (sources / 'assets').mkdir(parents=True)
    # A source asset must be visible to the freezer and identical in the source archive.
    (sources / 'assets' / 'locale-test.json').write_text('{"label":"Ordner"}')
    for name in ('launcher.py', 'requirements.txt', 'requirements-dev.txt', 'requirements-build.txt',
                 'requirements-legacy-arm64.txt', 'README.md', 'CHANGELOG.md',
                 'PARITY.md', 'TESTING.md', 'THIRD-PARTY.md', 'install-local.sh'):
        (linux / name).touch()
    for name in ('__init__.py', 'media_fetch.py', 'path_probe.py', 'gio_bridge.py', 'transfer_store.py',
                 'secret_bridge.py', 'gvfs_ftp_target.c', 'gvfs_ftp_media.py', 'oauth_child.py'):
        (sources / name).touch()
    shutil.copyfile(project / 'linux/opencommander/public_oauth.py', sources / 'public_oauth.py')
    shutil.copyfile(project / 'linux/build.sh', linux / 'build.sh')
    for folder in ('linux/licenses', 'linux/docs/handbuch', 'linux/docs/testplan', 'docs', 'release/linux'):
        (checkout / folder).mkdir(parents=True, exist_ok=True)
    for name in ('LICENSE', 'release/linux/stage-source.py', 'release/linux/check-package.py',
                 'docs/linux-abnahmefaelle.csv', 'docs/linux-mac-regressions-nachtest.csv'):
        shutil.copyfile(project / name, checkout / name)

    git = ['git', '-C', str(checkout)]
    subprocess.run([*git, 'init', '-q'], check=True)
    subprocess.run([*git, 'add', '.'], check=True)
    subprocess.run([*git, '-c', 'user.name=Package Test', '-c', 'user.email=package-test@example.invalid',
                    '-c', 'commit.gpgsign=false', 'commit', '-qm', 'Build fixture'], check=True)
    commit = subprocess.check_output([*git, 'rev-parse', 'HEAD'], text=True).strip()

    tools = tmp_path / 'bin'
    tools.mkdir()

    def script(path, body):
        path.write_text('#!/bin/sh\nset -eu\n' + body + '\n')
        path.chmod(0o755)

    script(tools / 'uname', 'case "$1" in -s) echo Linux ;; -m) echo x86_64 ;; *) exit 1 ;; esac')
    x11_helpers = {
        'libxcb-cursor0': 'libxcb-cursor.so.0', 'libxcb-icccm4': 'libxcb-icccm.so.4',
        'libxcb-keysyms1': 'libxcb-keysyms.so.1', 'libxcb-xkb1': 'libxcb-xkb.so.1',
        'libxkbcommon-x11-0': 'libxkbcommon-x11.so.0', 'libxcb-image0': 'libxcb-image.so.0',
        'libxcb-render-util0': 'libxcb-render-util.so.0', 'libxcb-res0': 'libxcb-res.so.0',
        'libxcb-shape0': 'libxcb-shape.so.0',
        'libxcb-util1': 'libxcb-util.so.1',
    }
    script(tools / 'apt-get', 'test "$1" = download\nshift\nfor package do touch "${package}_fixture.deb"; done')
    library_cases = '\n'.join(f'{package}) library={library} ;;' for package, library in x11_helpers.items())
    script(tools / 'dpkg-deb', f'''package=${{2##*/}}
package=${{package%_fixture.deb}}
case "$package" in
{library_cases}
libfuse3-dev) mkdir -p "$3/usr/include/fuse3"; exit 0 ;;
*) exit 1 ;;
esac
mkdir -p "$3/usr/share/doc/$package" "$3/usr/lib/x86_64-linux-gnu"
touch "$3/usr/share/doc/$package/copyright" "$3/usr/lib/x86_64-linux-gnu/$library"''')

    script(tools / 'cc', 'while [ "$1" != "-o" ]; do shift; done; touch "$2"')
    driver = tmp_path / 'build_driver.py'
    driver.write_text('''import json
import os
from pathlib import Path
import shutil
import sys

args = sys.argv[1:]
if args[:2] == ['-m', 'pip']:
    assert Path(args[-1]).is_file()
elif args[:1] == ['-c']:
    print('/native-library-fixture')
elif args[:2] == ['-m', 'PyInstaller']:
    staged = Path(args[args.index('--paths') + 1])
    assert Path(args[-1]) == staged / 'launcher.py' and Path(args[-1]).is_file(), args[-1]
    assert (staged / 'opencommander/assets/locale-test.json').is_file()
    bundle = Path(args[args.index('--distpath') + 1]) / 'opencommander'
    bundle.mkdir(parents=True)
    for index, arg in enumerate(args):
        if arg in ('--add-data', '--add-binary'):
            path, destination = args[index + 1].rsplit(':', 1)
            source = Path(path)
            if source == Path('/native-library-fixture'):
                continue
            target = bundle / '_internal' / destination
            assert source.exists(), source
            if source.is_dir():
                shutil.copytree(source, target, dirs_exist_ok=True)
            else:
                target.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(source, target / source.name)
    launcher = bundle / 'opencommander'
    report = dict(platform='Linux', ok=True, image=True, download=True, gui_copy=True, localization=True, offline_handbook=True,
                  qt_platform=os.environ['OC_FIXTURE_QPA'], window_exposed=os.environ['OC_FIXTURE_EXPOSED'] == '1')
    png = bytes.fromhex('89504e470d0a1a0a0000000d4948445200000001000000010804000000b51c0c020000000b4944415478da6364f80f00010501012718e3660000000049454e44ae426082')
    launcher.write_text(f'#!/usr/bin/env python3\\nimport os, sys\\nfrom pathlib import Path\\n'
                        f'assert Path(__file__).parents[1].name == "extracted package"\\n'
                        f'assert os.environ["QT_QPA_PLATFORM"] == {os.environ["OPENCOMMANDER_SMOKE_QPA_PLATFORM"]!r}\\n'
                        f'Path(sys.argv[sys.argv.index("--smoke-report") + 1]).write_text({json.dumps(report)!r})\\n'
                        f'Path(sys.argv[sys.argv.index("--screenshot") + 1]).write_bytes({png!r})\\n')
    launcher.chmod(0o755)
else:
    os.execv(sys.executable, [sys.executable, *args])
''')
    interpreter = linux / '.venv/bin/python'
    interpreter.parent.mkdir(parents=True)
    script(interpreter, f'exec {shlex.quote(sys.executable)} {shlex.quote(str(driver))} "$@"')

    env = {k: v for k, v in os.environ.items() if not k.startswith('OPENCOMMANDER_')}
    # Keep macOS tar from adding AppleDouble entries that Linux tar would not create.
    env.update(PATH=os.pathsep.join((str(tools), env['PATH'])), OPENCOMMANDER_BUILD_COMMIT=commit, COPYFILE_DISABLE='1',
               OPENCOMMANDER_SMOKE_QPA_PLATFORM=qt_platform, OC_FIXTURE_QPA=actual_platform, OC_FIXTURE_EXPOSED=str(int(exposed)))
    fixtures = {
        'google': {'installed': {'client_id': 'fixture.apps.googleusercontent.com', 'client_secret': 'test-value'}},
        'onedrive': {'client_id': '12345678-1234-1234-1234-123456789abc', 'flow': 'pkce'},
        'dropbox': {'client_id': 'fixtureappkey123', 'flow': 'pkce'},
    }
    for provider in clients:
        path = tmp_path / f'{provider} input.json'
        path.write_text(json.dumps(fixtures[provider]))
        env[f'OPENCOMMANDER_{provider.upper()}_OAUTH_FILE'] = str(path)
    artifacts = linux / 'artifacts'
    package = artifacts / 'OpenCommander-linux-x86_64.tar.gz'
    verification = artifacts / 'OpenCommander-linux-x86_64.verification.json'
    screenshot = artifacts / 'OpenCommander-linux-x86_64.app-window.png'
    checksums = artifacts / 'SHA256SUMS'
    if qt_platform != actual_platform or not exposed:
        artifacts.mkdir()
        for path in (package, verification, screenshot, checksums):
            path.write_bytes(b'previous validated artifact')
    result = subprocess.run(['sh', str(linux / 'build.sh')], env=env, cwd=checkout, capture_output=True, text=True, timeout=30)
    if qt_platform != actual_platform or not exposed:
        assert result.returncode and 'did not confirm the Linux smoke checks' in result.stderr
        assert all(path.read_bytes() == b'previous validated artifact'
                   for path in (package, verification, screenshot, checksums))
        return
    assert result.returncode == 0, (result.stdout, result.stderr)
    report = json.loads(verification.read_text())
    assert report['source']['matches_commit'] and report['source']['commit'] == commit and not report['errors']
    assert {provider for provider, configured in report['publisher_clients'].items() if configured} == set(clients)
    digest = hashlib.sha256(package.read_bytes()).hexdigest()
    assert report['sha256'] == digest == checksums.read_text().split()[0]
    assert report['app_window_screenshot'] == dict(file=screenshot.name, sha256=hashlib.sha256(screenshot.read_bytes()).hexdigest())
    assert report['extracted_package_smoke']['qt_platform'] == qt_platform
    assert report['extracted_package_smoke']['window_exposed'] is True
    with tarfile.open(package) as archive:
        names = set(archive.getnames())
    assert all(f'opencommander/_internal/{library}' in names for library in x11_helpers.values())
    assert all(f'opencommander/licenses/{package}-copyright' in names for package in x11_helpers)


def test_linux_source_revision_pins_staged_and_bundled_source(tmp_path):
    release = Path(__file__).resolve().parents[2] / 'release/linux'
    repo = tmp_path / 'checkout'
    source = repo / 'linux'
    module = source / 'opencommander/__init__.py'
    module.parent.mkdir(parents=True)
    module.write_bytes(b'entry = "reference"\n')
    for name in ('launcher.py', 'requirements.txt', 'requirements-dev.txt', 'requirements-build.txt',
                 'requirements-legacy-arm64.txt'):
        (source / name).touch()

    def git(*args):
        return subprocess.run(['git', *args], cwd=repo, check=True, capture_output=True, text=True).stdout.strip()

    git('init', '-q')
    git('add', '.')
    git('-c', 'user.name=Package Test', '-c', 'user.email=package-test@example.invalid',
        '-c', 'commit.gpgsign=false', 'commit', '-qm', 'Fixture sources')
    commit = git('rev-parse', 'HEAD')
    staged = tmp_path / 'stage'

    def stage(destination, expected=None):
        command = [sys.executable, str(release / 'stage-source.py'), str(repo), str(destination)]
        if expected:
            command += ['--expect-commit', expected]
        return subprocess.run(command, capture_output=True, check=False)

    pinned = stage(staged, commit)
    assert pinned.returncode == 0, pinned.stderr
    info = json.loads(pinned.stdout)
    assert info['commit'] == commit and info['matches_commit']
    module.write_bytes(b'entry = "edited after staging"\n')
    assert (staged / 'opencommander/__init__.py').read_bytes() != module.read_bytes()
    assert stage(tmp_path / 'refused', commit).returncode == 1
    changed = stage(tmp_path / 'developer')
    assert changed.returncode == 0
    assert json.loads(changed.stdout)['matches_commit'] is False

    archive = tmp_path / 'fixture.tar.gz'
    for change in (None, 'file', 'commit', 'extra'):
        with tarfile.open(archive, 'w:gz') as bundle:
            def write(name, data):
                item = tarfile.TarInfo('opencommander/' + name)
                item.mode = 0o755
                item.size = len(data)
                bundle.addfile(item, io.BytesIO(data))

            for name in ('opencommander', 'LICENSE', 'README.md', 'THIRD-PARTY.md', 'install-local.sh'):
                write(name, b'')
            write('SOURCE-REVISION.json', pinned.stdout)
            for relative in info['files']:
                file = module if change == 'file' and relative == 'opencommander/__init__.py' else staged / relative
                write('source/' + relative, file.read_bytes())
            if change == 'extra':
                write('source/extra.txt', b'extra source')
        expectation = 'f' * len(commit) if change == 'commit' else commit
        result = subprocess.run([sys.executable, str(release / 'check-package.py'), str(archive),
                                 '--expect-commit', expectation], capture_output=True, check=False)
        report = json.loads(result.stdout)
        assert report['source']['commit'] == commit
        expected = {
            None: [],
            'file': ['Bundled source differs from manifest: opencommander/__init__.py'],
            'commit': ['Bundled sources do not match the expected Git commit'],
            'extra': ['Unexpected bundled source: extra.txt'],
        }
        assert report['errors'] == expected[change]
        assert result.returncode == bool(change)


def test_publisher_audit_rejects_native_secret_and_escaping_link(tmp_path):
    archive=tmp_path/'fixture.tar.gz'
    with tarfile.open(archive,'w:gz') as output:
        for name in ('opencommander','LICENSE','README.md','THIRD-PARTY.md','install-local.sh'):
            info=tarfile.TarInfo('opencommander/'+name);info.mode=0o755
            output.addfile(info,io.BytesIO())
        data=json.dumps({'client_id':'fixtureappkey123','flow':'pkce','client_secret':'forbidden-field'}).encode()
        info=tarfile.TarInfo('opencommander/_internal/opencommander/assets/dropbox-oauth.json');info.size=len(data)
        output.addfile(info,io.BytesIO(data))
        info=tarfile.TarInfo('opencommander/_internal/bad-link');info.type=tarfile.SYMTYPE
        info.linkname='../../../opencommander/opencommander';output.addfile(info)
    script=Path(__file__).resolve().parents[2]/'release/linux/check-package.py'
    result=subprocess.run([sys.executable,str(script),str(archive),'--require-publisher','dropbox'],capture_output=True,text=True)
    value=json.loads(result.stdout)
    assert result.returncode==1
    assert 'Escaping package link' in value['errors'] and 'Invalid publisher client' in value['errors']
    assert not value['publisher_clients']['dropbox']
    assert 'forbidden-field' not in result.stdout and 'forbidden-field' not in result.stderr


def test_linux_desktop_supplement_matches_shipped_catalog():
    # Shallow CI checkouts need not contain the pinned macOS translation commit.
    linux = Path(__file__).resolve().parents[1]
    source = linux / 'docs/tools/desktop-supplement.json'
    catalog = linux / 'opencommander/assets/desktop-localization.json'
    supplement = json.loads(source.read_text(encoding='utf-8'))
    locales = json.loads(catalog.read_text(encoding='utf-8'))['locales']
    assert supplement.keys() == locales.keys()
    assert 'server_ftp_warning' in supplement['en']
    from opencommander.cloud_config import ICLOUD_ERRORS
    from opencommander.i18n import text
    assert ICLOUD_ERRORS.keys() <= supplement['en'].keys()
    for language, labels in supplement.items():
        assert labels.keys() == supplement['en'].keys(), language
        actual = locales[language]['messages']
        for key in ICLOUD_ERRORS:
            assert labels[key].strip() and text(language, key) == labels[key], (language, key)
        assert {key: actual[key] for key in labels} == labels, language


def test_linux_package_audit_verifies_acceptance_matrices(tmp_path):
    root = Path(__file__).resolve().parents[2]
    docs = root / 'docs'
    script = root / 'release/linux/check-package.py'
    archive = tmp_path / 'fixture.tar.gz'
    application_files = ['opencommander', 'LICENSE', 'README.md', 'THIRD-PARTY.md', 'install-local.sh']
    filenames = ['linux-abnahmefaelle.csv', 'linux-mac-regressions-nachtest.csv']

    for stale in (False, True):
        with tarfile.open(archive, 'w:gz') as bundle:
            for name in application_files:
                entry = tarfile.TarInfo('opencommander/' + name)
                entry.mode = 0o755
                bundle.addfile(entry, io.BytesIO())
            for name in filenames:
                data = (docs / name).read_bytes()
                if stale and name == filenames[0]:
                    data = b'older plan'
                entry = tarfile.TarInfo('opencommander/docs/testplan/' + name)
                entry.size = len(data)
                bundle.addfile(entry, io.BytesIO(data))
        result = subprocess.run([sys.executable, str(script), str(archive), '--acceptance-from', str(docs)],
                                capture_output=True, text=True, check=False)
        expected = [f'Acceptance matrix differs from source: {filenames[0]}'] if stale else []
        assert result.returncode == int(stale)
        assert json.loads(result.stdout)['errors'] == expected
