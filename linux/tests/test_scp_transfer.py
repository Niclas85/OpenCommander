import os
from pathlib import Path

import pytest

from opencommander import scp_transfer
from opencommander.operations import FileEngine


def test_scp_address_keeps_the_exact_filename_and_ipv6_port():
    source = scp_transfer.parse_address('scp://qa@[::1]:2222/data/Gr%C3%BCsse%20.txt')
    assert (source.user, source.host, source.port, str(source.path)) == ('qa', '[::1]', 2222, '/data/Grüsse .txt')


@pytest.mark.parametrize('address', [
    'scp://qa@host',
    'scp://qa@host/data/',
    'scp://host/data/file',
    'sftp://qa@host/data/file',
])
def test_scp_address_requires_one_named_remote_file(address):
    with pytest.raises(ValueError):
        scp_transfer.parse_address(address)


@pytest.mark.skipif(os.name == 'nt', reason='Linux OpenSSH SCP transfer')
def test_scp_download_uses_local_copy_history_and_preserves_an_existing_file(tmp_path, monkeypatch):
    from opencommander import scp_transfer

    target = tmp_path / 'target'
    target.mkdir()
    existing = target / 'QA File.txt'
    existing.write_bytes(b'keep this file')
    source = scp_transfer.parse_address('scp://qa@host/data/QA%20File.txt')
    engine = FileEngine(tmp_path / 'state')
    calls = []

    class Scp:
        returncode = 0

        def __init__(self, argv, **_options):
            calls.append(argv)
            (Path(argv[-1]) / source.path.name).write_bytes(b'synthetic transfer')

        def __enter__(self):
            return self

        def __exit__(self, *_):
            pass

        def poll(self):
            return self.returncode

    monkeypatch.setattr(scp_transfer.shutil, 'which', lambda _: '/fixture/scp')
    monkeypatch.setattr(scp_transfer.subprocess, 'Popen', Scp)
    operation = scp_transfer.download(engine, source, target)
    copied = Path(operation['records'][0]['destination'])
    assert copied != existing and copied.read_bytes() == b'synthetic transfer'
    assert '-O' in calls[0] and 'StrictHostKeyChecking=yes' in calls[0] and '-T' not in calls[0]
    engine.undo()
    assert existing.read_bytes() == b'keep this file' and not copied.exists()
