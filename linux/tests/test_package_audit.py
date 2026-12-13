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
@pytest.mark.parametrize('clients', [(), ('google',), ('onedrive',), ('dropbox',), ('google', 'onedrive', 'dropbox')])
def test_linux_build_preserves_pinned_sources_when_embedding_oauth(tmp_path, clients):
    project = Path(__file__).resolve().parents[2]
    checkout = tmp_path / 'build checkout'
    linux = checkout / 'linux'
    sources = linux / 'opencommander'
    (sources / 'assets').mkdir(parents=True)
    # A source asset must be visible to the freezer and identical in the source archive.
    (sources / 'assets' / 'locale-test.json').write_text('{"label":"Ordner"}')
    for name in ('launcher.py', 'requirements.txt', 'requirements-dev.txt', 'README.md', 'CHANGELOG.md',
                 'PARITY.md', 'TESTING.md', 'THIRD-PARTY.md', 'install-local.sh'):
        (linux / name).touch()
    for name in ('__init__.py', 'media_fetch.py', 'path_probe.py', 'gio_bridge.py', 'transfer_store.py', 'secret_bridge.py'):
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
    script(tools / 'apt-get', 'test "$1 $2" = "download libxcb-cursor0"\ntouch libxcb-cursor0_fixture.deb')
    script(tools / 'dpkg-deb', 'mkdir -p "$3/usr/share/doc/libxcb-cursor0"\ntouch "$3/usr/share/doc/libxcb-cursor0/copyright"')

    driver = tmp_path / 'build_driver.py'
    driver.write_text('''import os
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
        if arg == '--add-data':
            path, destination = args[index + 1].rsplit(':', 1)
            source = Path(path)
            target = bundle / '_internal' / destination
            assert source.exists(), source
            if source.is_dir():
                shutil.copytree(source, target, dirs_exist_ok=True)
            else:
                target.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(source, target / source.name)
    launcher = bundle / 'opencommander'
    report = '{"platform":"Linux","ok":true,"image":true,"download":true,"gui_copy":true}'
    launcher.write_text(f'#!/usr/bin/env python3\\nimport sys\\nfrom pathlib import Path\\nPath(sys.argv[3]).write_text({report!r})\\n')
    launcher.chmod(0o755)
else:
    os.execv(sys.executable, [sys.executable, *args])
''')
    interpreter = linux / '.venv/bin/python'
    interpreter.parent.mkdir(parents=True)
    script(interpreter, f'exec {shlex.quote(sys.executable)} {shlex.quote(str(driver))} "$@"')

    env = {k: v for k, v in os.environ.items() if not k.startswith('OPENCOMMANDER_')}
    # Keep macOS tar from adding AppleDouble entries that Linux tar would not create.
    env.update(PATH=os.pathsep.join((str(tools), env['PATH'])), OPENCOMMANDER_BUILD_COMMIT=commit, COPYFILE_DISABLE='1')
    fixtures = {
        'google': {'installed': {'client_id': 'fixture.apps.googleusercontent.com', 'client_secret': 'test-value'}},
        'onedrive': {'client_id': '12345678-1234-1234-1234-123456789abc', 'flow': 'pkce'},
        'dropbox': {'client_id': 'fixtureappkey123', 'flow': 'pkce'},
    }
    for provider in clients:
        path = tmp_path / f'{provider} input.json'
        path.write_text(json.dumps(fixtures[provider]))
        env[f'OPENCOMMANDER_{provider.upper()}_OAUTH_FILE'] = str(path)
    result = subprocess.run(['sh', str(linux / 'build.sh')], env=env, cwd=checkout, capture_output=True, text=True, timeout=30)
    assert result.returncode == 0, (result.stdout, result.stderr)
    artifacts = linux / 'artifacts'
    package = artifacts / 'OpenCommander-linux-x86_64.tar.gz'
    report = json.loads((artifacts / 'OpenCommander-linux-x86_64.verification.json').read_text())
    assert report['source']['matches_commit'] and report['source']['commit'] == commit and not report['errors']
    assert {provider for provider, configured in report['publisher_clients'].items() if configured} == set(clients)
    digest = hashlib.sha256(package.read_bytes()).hexdigest()
    assert report['sha256'] == digest == (artifacts / 'SHA256SUMS').read_text().split()[0]


def test_linux_source_revision_pins_staged_and_bundled_source(tmp_path):
    release = Path(__file__).resolve().parents[2] / 'release/linux'
    repo = tmp_path / 'checkout'
    source = repo / 'linux'
    module = source / 'opencommander/__init__.py'
    module.parent.mkdir(parents=True)
    module.write_bytes(b'entry = "reference"\n')
    for name in ('launcher.py', 'requirements.txt', 'requirements-dev.txt'):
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
