import json
from pathlib import Path
from threading import Event

import pytest

from opencommander import icloud_transfer
from opencommander.operations import SafetyError


@pytest.mark.parametrize('diagnostic,repairable', [
    ('HTTP error 421: invalid global session', True),
    ('validateSession failed: HTTP error 421 (Misdirected Request)', True),
    ('validateSession failed: HTTP error 503 (Service Unavailable)', False),
    (json.dumps({'level': 'fatal', 'msg': 'HTTP error 421 returned body: '
                 + json.dumps(json.dumps({'reason': 'Invalid global session'}))}), True),
    (json.dumps({'level': 'fatal', 'msg': 'HTTP error 421 returned body: '
                 + json.dumps(json.dumps({'reason': 'Invalid global session in filename'}))}), False),
    ('requestPCS: missing PCS cookies', True),
    ('HTTP error 421: generic gateway response', False),
])
def test_failed_icloud_mount_diagnoses_only_the_saved_session(tmp_path, monkeypatch, diagnostic, repairable):
    from opencommander import cloud_listing, server_connections, windows_mounts

    configuration = tmp_path / 'rclone.conf'
    identifier = 'oc_icloud'
    saved = {'type': 'iclouddrive', 'apple_id': 'qa@example.invalid', 'password': 'stored-secret',
             'cookies': 'saved-cookies', 'trust_token': 'saved-trust'}
    server_connections.write_config(configuration, identifier, saved)
    scoped = identifier + ':OpenCommander-QA'
    baseline = configuration.read_bytes()
    snapshots = []

    monkeypatch.setattr('opencommander.rclone_runtime.icloud_binary', lambda: 'icloud-helper.exe')
    monkeypatch.setattr('opencommander.windows_native.protect_private_directory', lambda directory: None)
    monkeypatch.setenv('RCLONE_ICLOUDDRIVE_PASSWORD', 'environment-secret')

    def query(command, cancel, deadline, *, environment, provider_kind, result_type):
        snapshot = Path(command[2])
        snapshots.append(snapshot)
        assert command[0] == 'icloud-helper.exe'
        assert command[-1] == scoped and '--stat' in command and '--ask-password=false' in command
        assert provider_kind == 'iclouddrive' and result_type is dict
        assert 'RCLONE_ICLOUDDRIVE_PASSWORD' not in environment
        assert dict(server_connections.read_config(snapshot)[identifier]) == {
            key: value for key, value in saved.items() if key != 'password'
        }
        raise cloud_listing.provider_error(diagnostic, provider_kind=provider_kind)

    monkeypatch.setattr(cloud_listing, 'query', query)
    profile = {'id': identifier, 'kind': 'iclouddrive'}
    if repairable:
        with pytest.raises(cloud_listing.CloudError) as error:
            windows_mounts._diagnose_icloud_mount_failure(configuration, profile, scoped, Event())
        assert error.value.repair_login
    else:
        assert windows_mounts._diagnose_icloud_mount_failure(configuration, profile, scoped, Event()) is None
    assert configuration.read_bytes() == baseline
    assert len(snapshots) == 1 and not snapshots[0].parent.exists()


@pytest.mark.parametrize('listing_id, revision, accepted', [
    ('FOLDER::com.apple.CloudDocs::fixture#revision:Prüfung', None, True),
    ('FOLDER::com.apple.CloudDocs::fixture#old', None, False),
    ('FOLDER::com.apple.CloudDocs::other#revision:Prüfung', None, False),
    ('FOLDER::com.apple.CloudDocs::fixture#', None, False),
    ('FOLDER::com.apple.CloudDocs::fixture#revision:Prüfung', 'inconsistent', False),
    ('FOLDER::com.apple.CloudDocs::fixture', 'revision:Prüfung', True),
])
def test_icloud_folder_listing_pins_its_id_and_embedded_revision(monkeypatch, tmp_path, listing_id,
                                                                 revision, accepted):
    from contextlib import nullcontext

    source = tmp_path / 'Prüfung'
    profile = {'id': 'oc_Test', 'kind': 'iclouddrive'}
    root = dict(version=1, namespace='icloud:' + '0' * 64, components=[source.name],
                directory=True, itemID='FOLDER::com.apple.CloudDocs::fixture',
                parentID='FOLDER::com.apple.CloudDocs::root', etag='revision:Prüfung')
    monkeypatch.setattr('opencommander.cloud_binding.require_profile_generation', lambda *args, **kwargs: None)
    monkeypatch.setattr('opencommander.external_cloud.profile_at_path',
                        lambda main, path, kinds: (profile, path.name))
    monkeypatch.setattr(icloud_transfer, 'scoped_config', lambda main, remote: nullcontext(tmp_path / 'rclone.conf'))
    monkeypatch.setattr(icloud_transfer, 'query', lambda *args, **kwargs: dict(version=1, root=root, entries=[]))
    selection = [listing_id, True, 0, '', revision]
    arguments = ('helper.exe', object(), source, profile, profile, source.name, selection, Event())

    if accepted:
        assert len(icloud_transfer._fingerprint(*arguments)) == 64
    else:
        with pytest.raises(SafetyError, match='iCloud source or connection changed'):
            icloud_transfer._fingerprint(*arguments)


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



@pytest.mark.parametrize('variant,expected', [
    ('quota', 'Cloud storage is full'),
    ('plain-413', None),
    ('rate-limit', 'Provider rate limit'),
    ('wrong-path', None),
    ('previous-attempt', None),
    ('newer-success', None),
])
def test_icloud_upload_uses_matching_current_rclone_result(tmp_path, monkeypatch, variant, expected):
    from datetime import datetime, timedelta, timezone
    from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
    from threading import Thread
    from opencommander import windows_mounts

    root = tmp_path / 'mount'
    profile = {'root': str(root), 'id': 'oc_icloud'}
    target = root / 'qa' / '.OpenCommanderTransfer-1234' / 'payload'
    name = target.relative_to(root).as_posix()
    now = datetime.now(timezone.utc)
    body = json.dumps({'serverErrorCode': 'QUOTA_EXCEEDED', 'private': 'DO-NOT-DISPLAY'})
    diagnostic = 'Failed to copy: HTTP error 413 (413 Request Entity Too Large) returned body: ' + json.dumps(body)
    if variant == 'plain-413':
        diagnostic = 'HTTP error 413 (413 Request Entity Too Large)'
    elif variant == 'rate-limit':
        diagnostic = 'HTTP error 429 (429 Too Many Requests) returned body: ' + body
    snapshot = {'name': name, 'checked': False, 'started_at': now.isoformat(),
                'completed_at': (now + timedelta(seconds=1)).isoformat(), 'error': diagnostic}
    if variant == 'wrong-path':
        snapshot['name'] = 'other/' + name
    elif variant == 'previous-attempt':
        snapshot['started_at'] = (now - timedelta(seconds=20)).isoformat()
    transfers = [snapshot]
    if variant == 'newer-success':
        transfers.append(dict(snapshot, error='', completed_at=(now + timedelta(seconds=2)).isoformat()))
    requests = []

    class Loopback(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_POST(self):
            assert self.path == '/core/transferred'
            assert self.headers['Authorization'] == 'Basic T3BlbkNvbW1hbmRlcjpmaXh0dXJl'
            self.rfile.read(int(self.headers['Content-Length']))
            requests.append(self.path)
            payload = json.dumps({'transferred': transfers}).encode()
            self.send_response(200)
            self.send_header('Content-Length', str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)

    with ThreadingHTTPServer(('127.0.0.1', 0), Loopback) as server:
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        port = server.server_address[1]
        monkeypatch.setattr(windows_mounts, 'mounted_process',
                            lambda path: (None, ['--rc-addr', f'127.0.0.1:{port}'], 'oc_icloud:qa', root))
        monkeypatch.setattr('opencommander.windows_native.keyring',
                            lambda *args: json.dumps({'port': port, 'password': 'fixture'}))
        try:
            error = windows_mounts.icloud_upload_diagnostic(target, profile, now.timestamp()-1)
        finally:
            server.shutdown()
            thread.join()
    assert requests == ['/core/transferred']
    if expected:
        assert expected in str(error) and 'DO-NOT-DISPLAY' not in str(error)
        assert error.retryable == (variant == 'rate-limit')
    else:
        assert error is None


@pytest.mark.parametrize('status,quota_code,expected', [
    (413, 'QUOTA_EXCEEDED', 'Cloud storage is full'),
    (413, 'PAYLOAD_TOO_LARGE', '1117'),
    (429, 'QUOTA_EXCEEDED', 'Provider rate limit'),
])
def test_icloud_upload_error_is_saved_without_provider_output(tmp_path, monkeypatch, status, quota_code, expected):
    import ctypes
    import os
    from opencommander import resumable_copy, windows_mounts
    from opencommander.cloud_binding import describe_transfer_failure
    from opencommander.cloud_listing import icloud_upload_error
    from opencommander.operations import FileEngine

    source = tmp_path / 'test.mp4'
    source.write_bytes(b'isolated upload sample')
    destination = tmp_path / 'target'
    destination.mkdir()
    engine = FileEngine(tmp_path / 'state')
    profile = {'kind': 'iclouddrive', 'id': 'oc_icloud', 'root': str(destination)}
    job = engine.transfers.create([source], destination, 'keep', profiles=[profile])
    details = 'HTTP error %s returned body: {"error_code":"%s","raw":"PRIVATE"}' % (status, quota_code)

    def fail_upload(engine, source_stream, descriptor, source, target, digest, *, read_path=None):
        os.close(descriptor)
        raise ctypes.WinError(1117)

    def diagnostic(target, selected, started):
        assert selected == profile and target.name == 'payload'
        return icloud_upload_error(details)

    monkeypatch.setattr(resumable_copy, 'write_rest', fail_upload)
    monkeypatch.setattr(windows_mounts, 'icloud_upload_diagnostic', diagnostic)
    with pytest.raises((RuntimeError, OSError), match=expected):
        engine.transfer(job['sources'], job['directory'], job_id=job['id'])
    restarted = FileEngine(engine.state_dir)
    saved = restarted.transfers.get(job['id'])
    assert saved['status'] == 'blocked' and expected in saved['last_error']
    assert 'PRIVATE' not in str(saved['errors'])
    if status == 429 or quota_code == 'QUOTA_EXCEEDED':
        german = describe_transfer_failure(saved['last_error'], german=True)
        english = describe_transfer_failure(saved['last_error'], german=False)
        assert 'Cloud-' in german and expected not in german
        assert expected in english and 'Cloud-' not in english
    assert not restarted.history
    assert not (destination / source.name).exists()
    assert source.read_bytes() == b'isolated upload sample'
