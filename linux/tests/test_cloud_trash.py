
from pathlib import Path
import os
import pytest

from opencommander import cloud_trash
from opencommander.filesystem import Entry
from opencommander.operations import FileEngine, SafetyError
from opencommander.online_ui import mount_path
from types import SimpleNamespace


@pytest.fixture
def drive(tmp_path):
    state = tmp_path / 'state'
    config = state / 'online/rclone.conf'
    config.parent.mkdir(parents=True)
    config.write_text('[oc_fixture]\ntype = drive\nscope = drive\n'
                      'token = {"refresh_token": "private-fixture", "access_token": "first"}\n',
                      encoding='utf-8')
    profile = dict(id='oc_fixture', kind='drive', remote_directory='qa')
    main = SimpleNamespace(state_dir=state, online_profiles=[profile])
    root = mount_path(state, profile['id'])
    info = dict(ID='item-7', Name='fixture.txt', Path='fixture.txt', IsDir=False, Size=11,
                ModTime='2026-12-11T09:00:00Z')
    entry = Entry(info['Name'], root / info['Name'], False, provider_id=info['ID'],
                  provider_version=cloud_trash.version(info))
    return main, config, profile, entry, info


@pytest.mark.parametrize(('kind', 'mode_flag'), [
    ('drive', '--drive-use-trash=true'), ('onedrive', '--onedrive-hard-delete=false'),
    ('dropbox', None), ('pcloud', None), ('iclouddrive', None),
])
def test_trash_commands_never_use_a_local_target(kind, mode_flag):
    profile = dict(id='oc_fixture', kind=kind, remote_directory='qa')
    file = cloud_trash._arguments('rclone', Path('profile.conf'), profile, 'sub/file.txt', False)
    folder = cloud_trash._arguments('rclone', Path('profile.conf'), profile, 'sub/folder', True)
    assert file[-3:] == ['deletefile', '--', 'oc_fixture:qa/sub/file.txt']
    assert folder[-5:] == ['--loopback', '--', 'operations/purge', 'fs=oc_fixture:qa', 'remote=sub/folder']
    assert '--retries' in file and file[file.index('--retries')+1] == '1'
    if mode_flag:
        assert mode_flag in file and mode_flag in folder


@pytest.mark.skipif(os.name != 'nt', reason='Windows pCloud and WebDAV aliases')
def test_mounted_pcloud_aliases_require_provider_trash(tmp_path, monkeypatch):
    from opencommander import operations, platform_support, windows_mounts

    managed = tmp_path / 'webdav'
    alias = tmp_path / 'shortcut'
    main = SimpleNamespace(online_profiles=[], integration_locations=[
        dict(path='P:/', name='pCloud Drive (P:)'), dict(path='R:/', name='Ordinary WebDAV')])
    original = platform_support.canonical_path

    def canonical(path):
        path = Path(path)
        return managed / path.relative_to(alias) if path.is_relative_to(alias) else original(path)

    monkeypatch.setattr(platform_support, 'canonical_path', canonical)
    monkeypatch.setattr(windows_mounts, '_pcloud_webdav_roots', frozenset({managed}))
    from opencommander import provider_mounts
    monkeypatch.setattr(provider_mounts, '_roots', {managed})
    original_share = operations.windows_smb_share
    monkeypatch.setattr(operations, 'windows_smb_share', lambda path: {
        'Q:': r'\\ewebdav.pcloud.com@SSL\DavWWWRoot', 'R:': r'\\other.test@SSL\DavWWWRoot',
    }.get(path.drive) or original_share(path))
    assert cloud_trash.provider_for(main, alias / 'test.txt') == 'pcloud'
    assert cloud_trash.provider_for(main, Path('Q:/test.txt')) == 'pcloud'
    assert cloud_trash.provider_for(main, Path('P:/test.txt')) == 'pcloud'
    assert cloud_trash.provider_for(main, Path('R:/test.txt')) is None
    assert cloud_trash.provider_for(main, Path(r'\\ewebdav.pcloud.com@SSL\DavWWWRoot\test.txt')) == 'pcloud'
    assert windows_mounts.pcloud_webdav_url('https://ewebdav.pcloud.com./some%20folder')
    assert not windows_mounts.pcloud_webdav_url('https://ewebdav.pcloud.com.other.test/')


def test_onedrive_publication_receipt_binds_the_item_and_quickxorhash(drive, monkeypatch):
    from threading import Event
    from opencommander import cloud_listing

    main, config, profile, entry, info = drive
    profile['kind'] = 'onedrive'
    config.write_text('[oc_fixture]\ntype = onedrive\n', encoding='utf-8')
    row = dict(info, Hashes={'QuickXorHash': 'a' * 40})
    commands = []
    def query(command, *args, **kwargs):
        commands.append(command)
        return [dict(row)]
    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'rclone')
    monkeypatch.setattr(cloud_listing, 'query', query)
    receipt = cloud_trash.mounted_move_file_receipt(main, entry.path, Event())
    assert receipt['version'][:2] == ['item-7', False]
    assert receipt['checksum'] == 'a' * 40
    command, = commands
    assert command[3:5] == ['lsjson', 'oc_fixture:qa']
    assert command[-4:] == ['--hash-type', 'quickxor', '--onedrive-hash-type', 'quickxor']
    row['ID'] = 'other-item'
    assert cloud_trash.mounted_move_file_receipt(main, entry.path, Event()) != receipt
    row['Hashes'] = {'SHA1': 'a' * 40}
    with pytest.raises(SafetyError, match='Cloud item or connection changed'):
        cloud_trash.mounted_move_file_receipt(main, entry.path, Event())


@pytest.mark.parametrize('changed', [False, True])
def test_dropbox_file_recycles_only_the_confirmed_revision(drive, monkeypatch, changed):
    from dataclasses import replace
    from io import BytesIO
    import json
    from threading import Event
    from urllib.error import HTTPError
    import urllib.request

    main, config, profile, original, info = drive
    profile['kind'] = 'dropbox'
    config.write_text('[oc_fixture]\ntype = dropbox\nroot_namespace = 123\n'
                      'token = {"access_token":"synthetic","refresh_token":"fixture"}\n',
                      encoding='utf-8')
    info['ID'] = 'id:fixture'
    entry = replace(original, provider_id=info['ID'], provider_version=cloud_trash.version(info))
    selection = cloud_trash.select(main, entry)
    engine = FileEngine(main.state_dir)
    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'rclone')
    monkeypatch.setattr(cloud_trash, '_parent_rows', lambda *args: [info])
    monkeypatch.setattr(cloud_trash.subprocess, 'run', lambda *args, **kwargs: pytest.fail('Unconditional trash attempt'))

    live_revision = '01234567890a'
    requests = []

    def request(req, timeout):
        payload = json.loads(req.data)
        requests.append((req.full_url.rsplit('/', 1)[-1], payload))
        assert json.loads(req.get_header('Dropbox-api-path-root'))['namespace_id'] == '123'
        assert payload['path'] == '/qa/fixture.txt'
        row = {'.tag': 'file', 'id': info['ID'], 'size': info['Size'], 'rev': live_revision}
        if req.full_url.endswith('/delete_v2'):
            if payload['parent_rev'] != live_revision:
                raise HTTPError(req.full_url, 409, 'stale revision', {}, BytesIO())
            row = {'metadata': row}
        return BytesIO(json.dumps(row).encode())

    monkeypatch.setattr(urllib.request, 'build_opener', lambda *_: SimpleNamespace(open=request))
    prepared = cloud_trash.prepare_trash_confirmation(main, [(selection, entry)], Event())
    assert prepared[0][0].recycle_version == live_revision
    assert 'recycle_version' not in cloud_trash.selection_record(prepared[0][0])
    if changed:
        live_revision = '01234567890b'
        with pytest.raises(SafetyError, match='Cloud item or connection changed'):
            cloud_trash.move_to_trash(main, engine, prepared)
        assert not engine.history
    else:
        cloud_trash.move_to_trash(main, engine, prepared)
        assert len(engine.history) == 1
    assert requests == [('get_metadata', {'path': '/qa/fixture.txt'}),
                        ('delete_v2', {'path': '/qa/fixture.txt', 'parent_rev': '01234567890a'})]


def test_stale_or_ambiguous_selection_never_launches_delete(drive, monkeypatch):
    main, _, _, entry, info = drive
    selection = cloud_trash.select(main, entry)
    engine = FileEngine(main.state_dir)
    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'rclone')
    monkeypatch.setattr(cloud_trash.subprocess, 'run', lambda *a, **k: pytest.fail('Unsafe write'))
    for rows in ([dict(info, ID='replacement')], [dict(info, Size=12)], [info, dict(info, Name='FIXTURE.txt')]):
        monkeypatch.setattr(cloud_trash, '_parent_rows', lambda *args: rows)
        with pytest.raises(SafetyError, match='Cloud item or connection changed'):
            cloud_trash.move_to_trash(main, engine, [(selection, entry)])
        assert not engine.history


def test_changed_account_mount_and_reserved_path_are_rejected(drive):
    main, config, profile, entry, _ = drive
    selection = cloud_trash.select(main, entry)
    config.write_text(config.read_text(encoding='utf-8').replace('private-fixture', 'different-account'), encoding='utf-8')
    if os.name == 'nt':
        from opencommander.cloud_binding import CloudBindingChanged
        refusal = pytest.raises(CloudBindingChanged, match='Confirm the account binding again')
    else:
        refusal = pytest.raises(SafetyError, match='Cloud item or connection changed')
    engine = FileEngine(main.state_dir)
    with refusal:
        cloud_trash.move_to_trash(main, engine, [(selection, entry)])
    assert not engine.history
    reserved = entry.path.parent / '.OpenCommanderTrash-fixture' / entry.name
    from dataclasses import replace
    with pytest.raises(SafetyError, match='Cloud item or connection changed'):
        cloud_trash.select(main, replace(entry, path=reserved))
    profile['external'] = True
    profile['mount_root'] = str(entry.path.parent)
    with pytest.raises(SafetyError, match='Provider trash is unavailable'):
        cloud_trash.select(main, entry)


def test_partial_batch_keeps_confirmed_history_without_local_recovery(drive, monkeypatch):
    from dataclasses import replace
    main, _, _, first, info = drive
    second_info = dict(info, Name='next.txt', Path='next.txt', ID='item-8')
    second = replace(first, name=second_info['Name'], path=first.path.with_name(second_info['Name']),
                     provider_id=second_info['ID'], provider_version=cloud_trash.version(second_info))
    selections = [(cloud_trash.select(main, entry), entry) for entry in (first, second)]
    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'rclone')
    monkeypatch.setattr(cloud_trash, '_parent_rows', lambda *args, trashed=False: [] if trashed else [info, second_info])
    calls = []

    def launch(command, **kwargs):
        calls.append(command)
        return SimpleNamespace(returncode=0 if len(calls) == 1 else 1, stderr=b'unknown error, no receipt')

    monkeypatch.setattr(cloud_trash.subprocess, 'run', launch)
    engine = FileEngine(main.state_dir)
    with pytest.raises(SafetyError, match='did not confirm trashing'):
        cloud_trash.move_to_trash(main, engine, selections)
    assert len(calls) == 2
    assert engine.latest_undoable() is None
    operation, = engine.history
    assert operation['label'] == 'provider_trash'
    assert [item['source'] for item in operation['records']] == [str(first.path)]
    assert operation['records'][0]['destination'] == 'Google Drive'
    assert 'did not confirm trashing' in operation['error']
    assert not first.path.parent.exists()
    with pytest.raises(SafetyError, match='Restore using the provider trash'):
        engine.undo(operation['id'])

@pytest.mark.parametrize(('remote_directory', 'graph_path'), [
    ('', 'fixture.txt'),
    ('QA/Unterordner/', 'QA/Unterordner/fixture.txt'),
])
def test_onedrive_trash_checks_path_from_provider_root(drive, monkeypatch, remote_directory, graph_path):
    from opencommander import onedrive_recycle

    main, config, profile, entry, info = drive
    profile.update(kind='onedrive', remote_directory=remote_directory)
    config.write_text('[oc_fixture]\ntype = onedrive\n', encoding='utf-8')
    selection = cloud_trash.select(main, entry)
    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'rclone')
    monkeypatch.setattr(cloud_trash, '_parent_rows', lambda *args: [info])
    destination = object()
    calls = []

    def prepare(path, profile_id, relative, selected, cancel):
        assert path == config and profile_id == profile['id'] and selected == entry
        calls.append(relative)
        return destination

    def recycle(path, profile_id, target, cancel):
        assert path == config and profile_id == profile['id'] and target is destination

    monkeypatch.setattr(onedrive_recycle, 'prepare_recycle', prepare)
    monkeypatch.setattr(onedrive_recycle, 'recycle', recycle)
    engine = FileEngine(main.state_dir)
    operation = cloud_trash.move_to_trash(main, engine, [(selection, entry)])
    assert calls == [graph_path]
    assert operation['records'][0]['destination'] == 'OneDrive'



@pytest.mark.parametrize('changed', [False, True])
def test_onedrive_trash_uses_the_version_from_its_confirmation(drive, monkeypatch, changed):
    from threading import Event

    from opencommander import onedrive_recycle

    main, config, profile, entry, info = drive
    profile['kind'] = 'onedrive'
    config.write_text('[oc_fixture]\ntype = onedrive\n', encoding='utf-8')
    selection = cloud_trash.select(main, entry)
    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'rclone')
    monkeypatch.setattr(cloud_trash, '_parent_rows', lambda *args: [info])
    old = onedrive_recycle.RecycleTarget('fixture-drive', 'fixture-item', '"original"')
    new = onedrive_recycle.RecycleTarget('fixture-drive', 'fixture-item', '"changed"')
    observed = iter([old, new if changed else old])
    monkeypatch.setattr(onedrive_recycle, 'prepare_recycle', lambda *_: next(observed))
    recycled = []
    monkeypatch.setattr(onedrive_recycle, 'recycle', lambda _, __, target, ___: recycled.append(target))

    prepared = cloud_trash.prepare_trash_confirmation(main, [(selection, entry)], Event())
    assert prepared[0][0].recycle_version == old.etag
    assert 'recycle_version' not in cloud_trash.selection_record(prepared[0][0])
    engine = FileEngine(main.state_dir)
    if changed:
        with pytest.raises(SafetyError, match='Cloud item or connection changed'):
            cloud_trash.move_to_trash(main, engine, prepared)
        assert not recycled and not engine.history
    else:
        operation = cloud_trash.move_to_trash(main, engine, prepared)
        assert recycled == [old]
        assert len(operation['records']) == 1


def test_verified_drive_read_rejects_changed_content_type(drive, monkeypatch):
    from dataclasses import replace
    from threading import Event

    main, _, _, original, info = drive
    binary = dict(info, Metadata={
        'content-type': 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    })
    native = dict(info, Metadata={'content-type': 'application/vnd.google-apps.document'})
    selection = cloud_trash.select(main, replace(original, provider_version=cloud_trash.version(binary, kind='drive')))
    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'rclone')
    monkeypatch.setattr(cloud_trash, '_parent_rows', lambda *args: [binary])
    cloud_trash.verify_read_selection(main, selection, Event())
    monkeypatch.setattr(cloud_trash, '_parent_rows', lambda *args: [native])
    with pytest.raises(SafetyError, match='Cloud item or connection changed'):
        cloud_trash.verify_read_selection(main, selection, Event())



def test_dropbox_folder_fingerprint_distinguishes_a_byte_identical_replacement(drive, monkeypatch):
    from threading import Event
    from opencommander import cloud_listing

    main, config, profile, entry, _ = drive
    profile['kind'] = 'dropbox'
    config.write_text('[oc_fixture]\ntype = dropbox\n', encoding='utf-8')
    folder = entry.path.with_name('folder')
    version = ('id:folder', True, -1, '2000-01-01T00:00:00Z', None)
    selection = cloud_trash.Selection(folder, 'folder', profile, 'folder', version, 'account')
    rows = [dict(Path='sub', ID='id:sub', IsDir=True),
            dict(Path='sub/file.txt', ID='id:first', IsDir=False, Size=5,
                 ModTime='2026-12-11T09:00:00Z', Hashes={'DropboxHash': 'a' * 64})]

    def query(command, cancel, deadline, **kwargs):
        assert '--recursive' in command and command[-1] == 'oc_fixture:qa/folder'
        return rows

    monkeypatch.setattr(cloud_trash, '_read_selected_item', lambda *args, **kwargs: None)
    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'rclone')
    monkeypatch.setattr(cloud_listing, 'query', query)
    root = dict(ID='id:folder', Name='folder', Path='folder', IsDir=True, Size=-1,
                ModTime=version[3])
    monkeypatch.setattr(cloud_trash, '_parent_rows', lambda *args, **kwargs: [root])

    def published_inventory():
        return cloud_trash.dropbox_destination_inventory(main, folder, profile, 'folder', Event())

    binding, published = published_inventory()
    assert binding == cloud_trash._identity(config, profile)
    assert published == {'.': (('id:folder', True), None), 'sub': (('id:sub', True), None),
                         'sub/file.txt': (('id:first', False, 5, rows[1]['ModTime']), 'a' * 64)}
    original = cloud_trash.dropbox_folder_fingerprint(main, selection, Event())
    rows.reverse()
    assert cloud_trash.dropbox_folder_fingerprint(main, selection, Event()) == original
    rows[0]['ID'] = 'id:replacement'
    assert cloud_trash.dropbox_folder_fingerprint(main, selection, Event()) != original
    assert published_inventory()[1] != published
    root.update(ID=None)
    with pytest.raises(SafetyError):
        published_inventory()


@pytest.mark.parametrize('mode', ['single', 'folder'])
def test_drive_binary_inventory_and_staging_reject_provider_replacement(drive, monkeypatch, tmp_path, mode):
    from hashlib import md5
    from threading import Event
    from opencommander import cloud_listing

    main, _, _, entry, info = drive
    cancel = Event()
    data = b'binary data'
    row = dict(info, Size=len(data), Hashes={'md5': md5(data, usedforsecurity=False).hexdigest()},
               Metadata={'content-type': 'application/octet-stream'})
    native = dict(row, Metadata={'content-type': 'application/vnd.google-apps.document'})
    root = dict(info, ID='folder-7', Name='Folder', Path='Folder', IsDir=True, Size=-1)
    source = entry.path if mode == 'single' else entry.path.parent / 'Folder'
    published = tmp_path / 'payload'
    if mode == 'folder':
        published.mkdir()
    staged = published if mode == 'single' else published / row['Name']
    staged.write_bytes(data)
    provider_row = row

    def query(command, *_args, **_kwargs):
        assert '--metadata' in command and 'MD5' in command
        assert command[command.index('--low-level-retries') + 1] == '1'
        if mode == 'folder' and '--recursive' not in command:
            return [root]
        return [provider_row]

    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'rclone')
    monkeypatch.setattr(cloud_listing, 'query', query)
    displayed = cloud_trash.version(row if mode == 'single' else root, kind='drive')
    fingerprint, inventory = cloud_trash.drive_copy_inventory(main, source, cancel, selected_version=displayed)
    assert cloud_trash.drive_copy_inventory(main, source, cancel)[0] == fingerprint
    cloud_trash.verify_drive_copy_payload(published, inventory, lambda: None)

    # A same-size substitute that happens after the staged copy began cannot publish.
    staged.write_bytes(b'different!!')
    with pytest.raises(SafetyError, match='Cloud item or connection changed'):
        cloud_trash.verify_drive_copy_payload(published, inventory, lambda: None)
    provider_row = native
    with pytest.raises(SafetyError, match='Cloud item or connection changed|explicit export'):
        cloud_trash.drive_copy_inventory(main, source, cancel, selected_version=displayed)
    assert staged.read_bytes() == b'different!!'
    if mode == 'folder':
        fingerprint, tree = cloud_trash.drive_copy_inventory(main, source, cancel, selected_version=displayed,
                                                            preserve_native=True)
        assert tree[row['Name']][0][0] == native['ID'] and tree[row['Name']][1] is None
        provider_row = dict(native, ModTime='2026-12-11T10:12:00Z')
        changed, _ = cloud_trash.drive_copy_inventory(main, source, cancel, selected_version=displayed,
                                                     preserve_native=True)
        assert changed != fingerprint


def test_prepared_drive_export_survives_rename_and_can_be_undone(drive, tmp_path, monkeypatch):
    from zipfile import ZipFile
    from opencommander import online_ui
    from opencommander.transfer_store import guards_for

    main, _, profile, initial, info = drive
    document = initial.path.with_name('native.docx')
    document.parent.mkdir(parents=True)
    with ZipFile(document, 'x') as output:
        output.writestr('[Content_Types].xml', '<Types/>')
        output.writestr('word/document.xml', 'Grüße, 日本語')
    info.update(Name=document.name, Path=document.name,
                Metadata={'content-type': 'application/vnd.google-apps.document'})
    selected = Entry(document.name, document, False, provider_id=info['ID'],
                     provider_version=cloud_trash.version(info, kind='drive'))
    selection = cloud_trash.select(main, selected)
    engine = FileEngine(main.state_dir)
    stage, record = cloud_trash.drive_export_record(engine, selection)
    target = tmp_path / 'target'
    target.mkdir()
    job = engine.transfers.create([stage / document.name], target, 'keep', guards_for([stage, target]),
                                  drive_export=record)
    monkeypatch.setattr(online_ui, 'mount_profile', lambda *args: None)
    calls = []

    def provider_rows(*args):
        calls.append(1)
        if len(calls) == 1:
            return [dict(info, ModTime='2026-12-11T09:05:00Z')]
        return [info]

    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'rclone')
    monkeypatch.setattr(cloud_trash, '_parent_rows', provider_rows)
    with pytest.raises(SafetyError, match='Cloud item or connection changed'):
        cloud_trash.prepare_drive_export(main, engine, job)
    assert not list(stage.iterdir()) and not list(target.iterdir())
    assert 'sha256' not in engine.transfers.get(job['id'])['drive_export']

    cloud_trash.prepare_drive_export(main, engine, job)
    assert len(calls) == 3
    staged = stage / document.name
    original_bytes = staged.read_bytes()
    renamed = document.with_name('renamed.docx')
    document.rename(renamed)
    engine = FileEngine(main.state_dir)
    job = engine.transfers.get(job['id'])
    assert job['drive_export']['sha256']
    staged.write_bytes(b'changed private staging')
    with pytest.raises(SafetyError, match='Prepared DOCX export changed'):
        cloud_trash.prepare_drive_export(main, engine, job)
    assert not list(target.iterdir())
    staged.write_bytes(original_bytes)
    engine.drive_copy_validator = cloud_trash.prepare_drive_export(main, engine, job)
    assert len(calls) == 3
    copy = target / document.name
    engine.transfer([staged], target, job_id=job['id'])
    assert list(target.iterdir()) == [copy]
    assert copy.read_bytes() == original_bytes
    assert not stage.exists()
    assert len(engine.history) == 1

    reopened = FileEngine(main.state_dir)
    reopened.undo()
    assert not copy.exists()
    assert renamed.read_bytes() == original_bytes


@pytest.mark.parametrize('issued', [False, True])
def test_native_drive_rename_keeps_history_only_if_write_might_have_run(drive, monkeypatch, issued):
    from opencommander.operations import Cancelled

    main, _, _, original, info = drive
    source = original.path.with_name('document.docx')
    info.update(Name=source.name, Path=source.name,
                Metadata={'content-type': 'application/vnd.google-apps.document'})
    entry = Entry(source.name, source, False, provider_id=info['ID'],
                  provider_version=cloud_trash.version(info, kind='drive'))
    selection = cloud_trash.select(main, entry)
    engine = FileEngine(main.state_dir)
    monkeypatch.setattr(cloud_trash, '_drive_move_state',
                        lambda *args: [('folder-1', selection.version), ('folder-1', None)])
    notified = []

    def interrupted(engine, main, record, *, on_write):
        assert record['drive_native'] and len(engine.history) == 1
        if issued:
            on_write()
        raise Cancelled('interrupted')

    monkeypatch.setattr(cloud_trash, '_apply_drive_rename_record', interrupted)
    with pytest.raises(Cancelled):
        cloud_trash.rename_native_drive(engine, main, selection, source.with_name('renamed.docx'),
                                        on_write=lambda: notified.append(True))
    assert len(notified) == issued
    assert len(FileEngine(main.state_dir).history) == issued


def test_native_drive_rename_recovers_lost_reply_and_binds_undo(drive, tmp_path, monkeypatch):
    from opencommander import online_ui, operations
    from opencommander.operations import UndoConflict

    main, _, profile, initial, info = drive
    source = initial.path.with_name('document.docx')
    destination = initial.path.with_name('renamed.docx')
    info.update(Name=source.name, Path=source.name,
                Metadata={'content-type': 'application/vnd.google-apps.document'})
    entry = Entry(source.name, source, False, provider_id=info['ID'],
                  provider_version=cloud_trash.version(info, kind='drive'))
    selection = cloud_trash.select(main, entry)
    engine = FileEngine(main.state_dir)
    observed = [('folder-1', selection.version), ('folder-1', None)]
    monkeypatch.setattr(online_ui, 'mount_profile', lambda *args: None)
    monkeypatch.setattr(cloud_trash, '_drive_move_state', lambda *args: list(observed))
    calls = []

    def lost_reply(first, second):
        calls.append((first, second))
        observed[:] = [('folder-1', None), ('folder-1', selection.version)]
        raise OSError('response lost')

    monkeypatch.setattr(operations, 'rename_new', lost_reply)
    identifier = '9' * 32
    result = cloud_trash.rename_native_drive(engine, main, selection, destination, label='move', job_id=identifier)
    assert result['id'] == identifier and len(result['records']) == 1
    reopened = FileEngine(main.state_dir)
    cloud_trash.rename_native_drive(reopened, main, selection, destination, label='move', job_id=identifier)
    assert calls == [(source, destination)]
    assert len(reopened.history) == 1

    wrong = tuple([*selection.version[:3], 'changed', selection.version[4]])
    for changed in ([('folder-2', None), ('folder-1', selection.version)],
                    [('folder-1', None), ('folder-1', wrong)],
                    [('folder-1', wrong), ('folder-1', selection.version)]):
        observed[:] = changed
        with pytest.raises(UndoConflict):
            cloud_trash._native_rename(reopened, main, selection, destination, ['folder-1', 'folder-1'], undo=True)
    assert calls == [(source, destination)]

    def restored(first, second):
        calls.append((first, second))
        observed[:] = [('folder-1', selection.version), ('folder-1', None)]

    observed[:] = [('folder-1', None), ('folder-1', selection.version)]
    monkeypatch.setattr(operations, 'rename_new', restored)
    cloud_trash._native_rename(reopened, main, selection, destination, ['folder-1', 'folder-1'], undo=True)
    cloud_trash._native_rename(reopened, main, selection, destination, ['folder-1', 'folder-1'], undo=True)
    assert calls == [(source, destination), (destination, source)]


@pytest.mark.parametrize('reply', ['failed', 'timeout'])
@pytest.mark.parametrize('same_id', [True, False])
def test_drive_trash_reconciles_only_the_same_object(drive, monkeypatch, reply, same_id):
    main, _, _, entry, info = drive
    selection = cloud_trash.select(main, entry)
    engine = FileEngine(main.state_dir)
    requests = []
    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'rclone')

    def list_items(*args, trashed=False):
        requests.append('trash' if trashed else 'active')
        return [info if not trashed or same_id else dict(info, ID='unrelated-item')]

    def write(*args, **kwargs):
        requests.append('write')
        if reply == 'timeout':
            raise cloud_trash.subprocess.TimeoutExpired([], kwargs['timeout'])
        return SimpleNamespace(returncode=1, stderr=b'interrupted reply')

    monkeypatch.setattr(cloud_trash, '_parent_rows', list_items)
    monkeypatch.setattr(cloud_trash.subprocess, 'run', write)
    if same_id:
        operation = cloud_trash.move_to_trash(main, engine, [(selection, entry)])
        assert len(operation['records']) == 1 and len(engine.history) == 1
    else:
        with pytest.raises(SafetyError, match='did not confirm trashing'):
            cloud_trash.move_to_trash(main, engine, [(selection, entry)])
        assert not engine.history
    assert requests == ['active', 'write', 'trash']
    assert not entry.path.parent.exists()


def test_drive_trash_receipt_survives_restart_without_recording_an_unproven_result(drive, monkeypatch):
    main, _, _, entry, info = drive
    first = FileEngine(main.state_dir)
    operation = first.begin('provider_trash')
    selection = cloud_trash.select(main, entry)
    action = first.remember_provider_trash(operation, selection)
    restored = FileEngine(main.state_dir)
    assert not restored.history and restored.pending_provider_trash == [action]
    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'rclone')
    monkeypatch.setattr(cloud_trash.subprocess, 'run', lambda *args, **kwargs: pytest.fail('Recovery must not write'))
    replies = [[dict(info, ID='other')], [info], [info]]

    def read(*args, trashed=False):
        assert trashed
        return replies.pop(0)

    monkeypatch.setattr(cloud_trash, '_parent_rows', read)
    assert cloud_trash.reconcile_saved_drive_trash(main, restored, [action]) == 0
    assert not restored.history and restored.pending_provider_trash == [action]
    assert cloud_trash.reconcile_saved_drive_trash(main, restored, [action]) == 1
    assert cloud_trash.reconcile_saved_drive_trash(main, restored, [action]) == 0
    final = FileEngine(main.state_dir)
    assert not final.pending_provider_trash
    assert len(final.history) == 1 and final.history[0]['id'] == operation['id']
    assert len(final.history[0]['records']) == 1


@pytest.mark.parametrize('outcome', ['still_active', 'unconfirmed', 'already_trashed'])
def test_drive_trash_permission_denial_only_discards_a_proven_unapplied_intent(drive, monkeypatch, outcome):
    main, _, _, entry, info = drive
    selection = cloud_trash.select(main, entry)
    engine = FileEngine(main.state_dir)
    queries = []

    def read(*args, trashed=False):
        queries.append(trashed)
        return [info] if (len(queries) == 1 or trashed and outcome == 'already_trashed'
                          or not trashed and outcome == 'still_active') else []

    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'rclone')
    monkeypatch.setattr(cloud_trash, '_parent_rows', read)
    monkeypatch.setattr(cloud_trash.subprocess, 'run',
                        lambda *args, **kwargs: SimpleNamespace(returncode=1, stderr=b'403 Forbidden'))

    if outcome == 'already_trashed':
        operation = cloud_trash.move_to_trash(main, engine, [(selection, entry)])
        assert len(operation['records']) == 1
        assert queries == [False, True]
    else:
        message = 'Provider denied the trash operation' if outcome == 'still_active' else 'did not confirm trashing'
        with pytest.raises(SafetyError, match=message):
            cloud_trash.move_to_trash(main, engine, [(selection, entry)])
        assert queries == [False, True, False]

    reopened = FileEngine(main.state_dir)
    assert len(reopened.history) == (1 if outcome == 'already_trashed' else 0)
    assert len(reopened.pending_provider_trash) == (1 if outcome == 'unconfirmed' else 0)
    if outcome == 'still_active':
        monkeypatch.setattr(cloud_trash, '_parent_rows', lambda *args, **kwargs: pytest.fail('No pending mutation'))
        assert cloud_trash.reconcile_saved_drive_trash(main, reopened, reopened.pending_provider_trash) == 0


def test_drive_case_rename_binds_parent_and_uses_conditional_metadata_update(drive, monkeypatch):
    import io
    import urllib.request

    main, _, _, initial, info = drive
    source = initial.path.with_name('Box')
    entry = Entry(source.name, source, True, provider_id=info['ID'],
                  provider_version=cloud_trash.version(dict(info, IsDir=True), kind='drive'))
    selection = cloud_trash.select(main, entry)
    requests = []
    parent = 'different-folder'

    class Response(io.BytesIO):
        headers = {'ETag': '"revision-1"'}

    def open_request(request, timeout):
        requests.append(request)
        assert timeout == 15 and '/files/item-7?' in request.full_url
        if request.get_method() == 'GET':
            data = dict(id='item-7', name='Box', parents=[parent], trashed=False,
                        mimeType='application/vnd.google-apps.folder')
        else:
            data = dict(id='item-7', name='bOX')
        return Response(cloud_trash.json.dumps(data).encode())

    monkeypatch.setattr(urllib.request, 'urlopen', open_request)
    with pytest.raises(SafetyError, match='Cloud item or connection changed'):
        cloud_trash._rename_drive_case(main, selection, source, source.with_name('bOX'), 'intended-folder', lambda: None)
    assert [request.get_method() for request in requests] == ['GET']
    parent = 'intended-folder'
    cloud_trash._rename_drive_case(main, selection, source, source.with_name('bOX'), parent, lambda: None)
    assert [request.get_method() for request in requests] == ['GET', 'GET', 'PATCH']
    assert requests[-1].get_header('If-match') == '"revision-1"'
    assert cloud_trash.json.loads(requests[-1].data) == {'name': 'bOX'}


@pytest.mark.skipif(os.name != 'nt', reason='Windows provider replacement receipt')
def test_drive_replacement_undo_checks_backup_before_touching_incoming_folder(drive, monkeypatch):
    main, _, _, entry, info = drive
    original = entry.path.with_name('Box')
    folder = Entry(original.name, original, True, provider_id=info['ID'],
                   provider_version=cloud_trash.version(dict(info, IsDir=True), kind='drive'))
    selected = cloud_trash.select(main, folder)
    engine = FileEngine(main.state_dir)
    operation = engine.begin('move')
    hidden = original.with_name('.OpenCommanderDriveReplace-' + operation['id'])
    parents = [('folder-identity', selected.version), ('folder-identity', None)]
    previous = cloud_trash._drive_rename_record(
        selected, hidden, parents, 'original-target-tree', protected_target=True)
    incoming = cloud_trash._drive_rename_record(selected, original, parents, 'incoming-tree')
    operation['records'][:] = [previous, incoming]
    engine.save()
    monkeypatch.setattr(cloud_trash, '_drive_history_main', lambda _: main)
    monkeypatch.setattr(cloud_trash, '_drive_rename_tree', lambda *args: 'modified-target-tree')
    monkeypatch.setattr(cloud_trash, '_apply_drive_rename_record', lambda *a, **k: pytest.fail('Undo must not write'))
    from opencommander.operations import UndoConflict
    with pytest.raises(UndoConflict, match='Google recovery folder changed'):
        engine.undo(operation['id'])
    assert operation['records'] == [previous, incoming]
    assert operation['undo_error']['code'] == 'drive_backup_changed'


def test_dropbox_move_hash_uses_raw_binary_hashes_for_each_provider_block(tmp_path):
    from hashlib import sha256
    path = tmp_path / 'prepared.docx'
    for chunks in ((), (b'first',), (b'a' * (4 * 1024 * 1024), b'second')):
        path.write_bytes(b''.join(chunks))
        expected = sha256(b''.join(sha256(chunk).digest() for chunk in chunks)).hexdigest()
        assert cloud_trash._dropbox_content_hash(path, lambda: None) == expected


@pytest.mark.parametrize('hash_name', ['dropbox', 'DropboxHash'])
def test_native_move_reads_dropbox_hash_from_rclone_listing(tmp_path, monkeypatch, hash_name):
    from opencommander import cloud_listing
    from threading import Event

    profile = dict(id='oc_fixture', kind='dropbox', remote_directory='qa')
    main = SimpleNamespace(state_dir=tmp_path, online_profiles=[profile])
    path = mount_path(tmp_path, profile['id']) / 'document.docx'
    expected_hash = 'c' * 64
    monkeypatch.setattr(cloud_trash, '_identity', lambda *_: 'qa-account')
    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'rclone')

    def query(command, *_args, **_kwargs):
        assert command[command.index('--hash-type') + 1] == 'dropbox'
        return [dict(Name=path.name, Path=path.name, ID='id:document', IsDir=False,
                     Hashes={hash_name: expected_hash})]

    monkeypatch.setattr(cloud_listing, 'query', query)
    authorization = dict(profile=profile, identity='qa-account')
    assert cloud_trash._read_move_dropbox(main, authorization, path, SimpleNamespace(cancel=Event())) == {
        'id': 'id:document', 'hash': expected_hash}


def test_docx_contents_ignore_zip_metadata_but_check_all_document_parts():
    from io import BytesIO
    from zipfile import ZIP_DEFLATED, ZipFile

    entries = {'[Content_Types].xml': b'types', 'word/document.xml': b'text', 'word/comments.xml': b'comments'}

    def proof(order, *, year, compression, changed=False):
        from zipfile import ZipInfo
        archive = BytesIO()
        with ZipFile(archive, 'w') as document:
            for name in order:
                entry = ZipInfo(name, date_time=(year, 1, 1, 0, 0, 0))
                data = b'edited comments' if changed and name == 'word/comments.xml' else entries[name]
                document.writestr(entry, data, compress_type=compression)
        return cloud_trash._docx_contents(archive, lambda: None)

    original = proof(entries, year=2025, compression=0)
    assert original == proof(reversed(entries), year=2026, compression=ZIP_DEFLATED)
    assert original != proof(entries, year=2026, compression=ZIP_DEFLATED, changed=True)
