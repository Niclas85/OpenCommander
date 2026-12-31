"""Windows 732 supplemental provider tests. No provider credentials or network."""
from pathlib import Path
from threading import Event
from types import SimpleNamespace

import pytest
from PySide6.QtWidgets import QMessageBox
from test_ui import app, window
from opencommander import cloud_listing, cloud_trash, filesystem, online_ui, rclone_runtime
from opencommander.external_cloud import root_for


@pytest.mark.parametrize(('folder', 'kind'), [
    ('Google Drive', 'drive'), ('iCloudDrive', 'iclouddrive'),
    ('Dropbox', 'dropbox'), ('pCloud Drive', 'pcloud'), ('Unternehmen', 'dropbox'),
])
def test_sync_discovery_blocks_local_removal(window, monkeypatch, tmp_path, folder, kind):
    import json
    home = tmp_path / 'qa_user'
    root = home / folder
    child = root / 'pending' / 'note.txt'
    child.parent.mkdir(parents=True)
    child.write_bytes(b'still uploading')
    monkeypatch.setenv('LOCALAPPDATA', str(home))
    if folder == 'Unternehmen':
        (home / 'Dropbox').mkdir()
        (home / 'Dropbox/info.json').write_text(json.dumps({'business': {'path': str(root)}}))
    roots = filesystem.cloud_provider_candidates(home)
    assert roots[root] == kind
    monkeypatch.setattr(window, 'local_cloud_providers', roots, raising=False)
    monkeypatch.setattr(window, 'local_cloud_places', [root], raising=False)
    notices = []
    monkeypatch.setattr(QMessageBox, 'information', lambda *args: notices.append(args[2]))
    monkeypatch.setattr('opencommander.windows_trash_ui.choose', lambda *_: pytest.fail('local delete'))
    for path in (child, child.parent):
        assert cloud_trash.provider_for(window, path) == kind
        for permanent in (False, True):
            entry = filesystem.Entry(path.name, path, path == child.parent)
            assert window.confirm_removal([entry], window, permanent=permanent) is None
    assert len(notices) == 4 and all(notices)
    assert child.read_bytes() == b'still uploading' and not window.engine.history


def test_pcloud_eu_saved_listing_offline_reopen(tmp_path, monkeypatch):
    config = tmp_path / 'online/rclone.conf'
    config.parent.mkdir()
    config.write_text('[oc_qa]\ntype = pcloud\nhostname = eapi.pcloud.com\n'
                      'token = {"access_token":"fixture"}\n', encoding='utf-8')
    original = config.read_bytes()
    profile = dict(id='oc_qa', kind='pcloud', name='QA EU', remote_directory='QA')
    monkeypatch.setattr(rclone_runtime, 'binary', lambda: 'test-only')
    calls = []

    def query(command, *args, **kwargs):
        assert 'lsjson' in command and 'oc_qa:QA' in command
        calls.append(command)
        if offline:
            raise cloud_listing.provider_error('network is unreachable', provider_kind='pcloud')
        return [dict(Name='See.txt', Path='See.txt', IsDir=False, Size=7,
                     ID='qa1', ModTime='2026-12-31T10:00:00Z')]

    monkeypatch.setattr(cloud_listing, 'query', query)
    for offline in (False, True, False):
        main = SimpleNamespace(state_dir=tmp_path, online_profiles=[profile], external_cloud_profiles=[])
        directory = root_for(main, profile)
        if offline:
            with pytest.raises(cloud_listing.CloudError) as error:
                online_ui.list_cloud(main, profile, directory, Event())
            assert error.value.retryable and not error.value.repair_login
        else:
            assert [e.name for e in online_ui.list_cloud(main, profile, directory, Event())] == ['See.txt']
        assert config.read_bytes() == original
    assert len(calls) >= 3


@pytest.mark.parametrize('outcome', ['ok', 'conflict', 'changed', 'partial'])
def test_pcloud_eu_file_and_folder_receipts(tmp_path, monkeypatch, outcome):
    from opencommander.operations import FileEngine, SafetyError

    config = tmp_path / 'online/rclone.conf'
    config.parent.mkdir()
    config.write_text('[oc_qa]\ntype = pcloud\nhostname = eapi.pcloud.com\n'
                      'token = {"access_token":"fixture"}\n', encoding='utf-8')
    profile = dict(id='oc_qa', kind='pcloud', name='QA EU', remote_directory='QA')
    main = SimpleNamespace(state_dir=tmp_path, online_profiles=[profile], external_cloud_profiles=[])
    engine = FileEngine(tmp_path)
    root = root_for(main, profile)
    rows = [dict(Name=name, Path=name, ID='qa'+str(i), Size=7, IsDir=i == 1,
                 ModTime='2026-12-31T10:00:00Z')
            for i, name in enumerate(('See.txt', 'Album', 'Control.txt'))]
    entries = [filesystem.Entry(row['Name'], root / row['Name'], row['IsDir'],
                                provider_id=row['ID'], provider_version=cloud_trash.version(row, kind='pcloud'))
               for row in rows]
    selected = [(cloud_trash.select(main, e), e) for e in entries[:2]]
    monkeypatch.setattr(rclone_runtime, 'binary', lambda: 'fixture')
    monkeypatch.setattr(cloud_trash, '_parent_rows', lambda *_args, **_kwargs: rows)
    commands = []

    def run(command, **kwargs):
        commands.append(command)
        if len(commands) == 1:
            assert command[-3:] == ['deletefile', '--', 'oc_qa:QA/See.txt']
        else:
            assert command[-3:] == ['operations/purge', 'fs=oc_qa:QA', 'remote=Album']
        failed = len(commands) == 2 and outcome == 'partial'
        return SimpleNamespace(returncode=int(failed), stderr=b'connection reset' if failed else b'')

    monkeypatch.setattr(cloud_trash, 'subprocess', SimpleNamespace(
        run=run, DEVNULL=-3, PIPE=-1, TimeoutExpired=cloud_trash.subprocess.TimeoutExpired))
    if outcome == 'conflict':
        rows.append(dict(rows[0], ID='different'))
    if outcome == 'changed':
        rows[0]['ID'] = 'new'
    if outcome == 'ok':
        cloud_trash.move_to_trash(main, engine, selected)
    else:
        with pytest.raises(SafetyError):
            cloud_trash.move_to_trash(main, engine, selected)
    assert len(commands) == (2 if outcome in ('ok', 'partial') else 0)
    receipts = [r for op in FileEngine(tmp_path).history for r in op['records']]
    assert [Path(r['source']).name for r in receipts] == ['See.txt', 'Album'][
        :{'ok': 2, 'partial': 1}.get(outcome, 0)]
    assert all(r['kind'] == 'provider_trash' and 'pCloud' in r['destination'] for r in receipts)


@pytest.mark.parametrize(('diagnostic', 'retry'), [
    ('dial tcp 127.0.0.1:443: connectex: No connection could be made because the target machine actively refused it.', True),
    ('dial tcp [::1]:443: connectex: Es konnte keine Verbindung hergestellt werden, da der Zielcomputer die Verbindung aktiv verweigerte.', True),
    ('dial tcp 127.0.0.1:443: connectex: Access is denied.', False),
    ('HTTP 403 Forbidden', False),
])
def test_windows_connection_refused_is_transient(diagnostic, retry):
    import json
    error = cloud_listing.provider_error(json.dumps(dict(level='critical', msg=diagnostic)),
                                         provider_kind='pcloud')
    assert error.retryable is retry
    assert not error.repair_login
