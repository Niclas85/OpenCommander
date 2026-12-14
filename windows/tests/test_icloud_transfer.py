from pathlib import Path
from threading import Event

import pytest

from opencommander import icloud_transfer
from opencommander.operations import SafetyError


def test_icloud_copy_pins_provider_proof_and_checks_it_at_publication(monkeypatch, tmp_path):
    source = tmp_path / 'fixture.bin'
    profile = {'id': 'oc_Test', 'kind': 'iclouddrive'}
    listing_version = ['FILE::com.apple.CloudDocs::fixture', False, 42, '', 'old-etag']
    job = {'sources': [str(source)], 'roots': None, 'profiles': [profile],
           'icloud_source_selections': {str(source): listing_version}}
    proof = ['original']
    monkeypatch.setattr(icloud_transfer.rclone_runtime, 'icloud_binary', lambda: 'helper.exe')
    monkeypatch.setattr('opencommander.external_cloud.profile_at_path',
                        lambda main, path, kinds: (profile, Path(path).name))

    def fingerprint(binary, main, path, current, required, relative, selected, cancel):
        assert current == required == profile
        assert path == source and relative == source.name and selected == listing_version
        return proof[0]

    monkeypatch.setattr(icloud_transfer, '_fingerprint', fingerprint)
    verify = icloud_transfer.prepare_copy(object(), job, Event())
    assert job['icloud_source_proofs'] == {str(source): 'original'}
    verify(source)
    proof[0] = 'replacement'
    with pytest.raises(SafetyError, match='iCloud source or connection changed'):
        verify(source)
    with pytest.raises(SafetyError, match='iCloud source or connection changed'):
        icloud_transfer.prepare_copy(object(), job, Event())
    monkeypatch.setattr(icloud_transfer.rclone_runtime, 'icloud_binary', lambda: None)
    with pytest.raises(SafetyError, match='Could not verify the iCloud file version'):
        icloud_transfer.prepare_copy(object(), job, Event())
    assert job['icloud_source_proofs'] == {str(source): 'original'}
