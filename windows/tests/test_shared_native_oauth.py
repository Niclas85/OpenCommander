"""Run the shared native oauth suite on Windows."""
import json
import pytest
from test_native_oauth import *


@pytest.mark.parametrize('cancel_save', [False, True])
def test_onedrive_keeps_browser_consent_when_windows_locks_the_login_draft(tmp_path, monkeypatch, cancel_save):
    from threading import Event
    import win32con
    import win32file
    from opencommander import native_oauth, online_ui, server_connections

    path = tmp_path / 'private-login.conf'
    identifier = 'oc_onedrive'
    before = dict(type='onedrive', token='previous authorization')
    control = dict(type='dropbox', token='independent authorization')
    save = server_connections.write_config
    save(path, identifier, before)
    save(path, 'oc_control', control)
    initial = path.read_bytes()

    cancel = Event()
    authorizations, attempts, windows_errors = [], [], []
    token = {'access_token': 'new test access', 'refresh_token': 'new test renewal'}
    handle = None

    def authorize(*args):
        nonlocal handle
        authorizations.append(True)
        handle = win32file.CreateFile(str(path), win32con.GENERIC_READ, win32con.FILE_SHARE_READ,
                                      None, win32con.OPEN_EXISTING, 0, None)
        return token

    def write(config, profile, section):
        nonlocal handle
        attempts.append(json.loads(section['token']))
        try:
            save(config, profile, section)
        except OSError as error:
            windows_errors.append(error.winerror)
            handle.Close()
            handle = None
            if cancel_save:
                cancel.set()
            raise

    monkeypatch.setattr(native_oauth, 'authorize', authorize)
    monkeypatch.setattr(server_connections, 'write_config', write)
    try:
        args = (path, identifier, 'onedrive', {'client_id': 'test-client'}, cancel, lambda url: None)
        if cancel_save:
            with pytest.raises(RuntimeError, match='Cancelled'):
                online_ui.native_login(*args)
        else:
            online_ui.native_login(*args)
    finally:
        if handle is not None:
            handle.Close()

    assert authorizations == [True]
    assert len(windows_errors) == 1 and windows_errors[0] in (5, 32, 33)
    assert attempts == ([token] if cancel_save else [token, token])
    saved = server_connections.read_config(path)
    assert dict(saved['oc_control']) == control
    if cancel_save:
        assert path.read_bytes() == initial
    else:
        assert json.loads(saved[identifier]['token']) == token
