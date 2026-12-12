import io
import json
from pathlib import Path
import subprocess
import sys
import tarfile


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
