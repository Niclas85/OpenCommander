import io
import json
from pathlib import Path
import subprocess
import sys
import tarfile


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
