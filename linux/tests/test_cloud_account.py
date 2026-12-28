import io
import json

import pytest

from opencommander import cloud_account


@pytest.mark.parametrize('kind,payload,name', [
    ('drive', {'user': {'emailAddress': 'test@example.invalid'}}, 'test@example.invalid'),
    ('onedrive', {'owner': {'user': {'displayName': 'QA'}}, 'id': 'selected'}, 'QA'),
    ('onedrive', {'owner': {'user': {'displayName': 'Other'}}, 'id': 'different'}, ''),
    ('dropbox', {'name': {'display_name': 'QA'}}, 'QA'),
    ('pcloud', {'result': 0, 'email': 'test@example.invalid'}, 'test@example.invalid'),
    ('pcloud', {'result': 1000, 'email': 'test@example.invalid'}, ''),
])
def test_display_account_without_reading_folders(monkeypatch, kind, payload, name):
    class Opener:
        def open(self, request, timeout):
            assert request.type == 'https'
            assert 'fixture' not in request.full_url
            assert request.get_method() == ('POST' if kind == 'dropbox' else 'GET')
            assert 'files/' not in request.full_url
            if kind == 'pcloud':
                assert request.host == 'eapi.pcloud.com'
            return io.BytesIO(json.dumps(payload).encode())
    monkeypatch.setattr(cloud_account, 'build_opener', lambda _: Opener())
    config = dict(token='{"access_token":"fixture"}', hostname='eapi.pcloud.com', drive_id='selected')
    assert cloud_account.provider_account(kind, config, 4) == name


def test_apple_account_requires_valid_session(monkeypatch):
    from opencommander import icloud_batch_rename as icloud
    calls = []
    monkeypatch.setattr(icloud, 'cookies', lambda _: 'synthetic')
    monkeypatch.setattr(icloud, 'validate_account', calls.append)
    assert cloud_account.provider_account('iclouddrive', dict(apple_id='QA'), 5) == 'QA'
    assert calls == ['synthetic']
