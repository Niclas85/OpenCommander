from datetime import datetime
from io import BytesIO
from pathlib import Path
from threading import Event
from urllib.error import HTTPError

import pytest

from opencommander import onedrive_recycle
from opencommander.filesystem import Entry
from opencommander.operations import Cancelled


@pytest.fixture
def item(tmp_path):
    config = tmp_path / 'rclone.conf'
    config.write_text('[oc_fixture]\ntype = onedrive\ndrive_id = Drive42\ntoken = {"access_token":"fixture"}\n')
    timestamp = '2026-12-10T09:10:11+00:00'
    entry = Entry('Grüße #4.txt', Path('selection'), False, size=7,
                  modified=datetime.fromisoformat(timestamp).timestamp(), provider_id='Drive42#item42')
    metadata = dict(id='item42', name=entry.name, size=entry.size, file={},
                    eTag='"version-1"', lastModifiedDateTime=timestamp,
                    parentReference=dict(driveId='Drive42', id='parent42'))
    return config, entry, metadata


def test_recycle_uses_snapshot_etag_and_checked_item_id(monkeypatch, item):
    config, entry, metadata = item
    calls = []

    def request(route, token, *, etag=None):
        calls.append((route, etag))
        return metadata

    monkeypatch.setattr(onedrive_recycle, '_request', request)
    target = onedrive_recycle.prepare_recycle(config, 'oc_fixture', 'nested/' + entry.name, entry, Event())
    metadata['eTag'] = '"version-2"'
    onedrive_recycle.recycle(config, 'oc_fixture', target, Event())

    assert calls == [
        ('/drives/Drive42/root:/nested/Gr%C3%BC%C3%9Fe%20%234.txt', None),
        ('/drives/Drive42/items/item42', '"version-1"'),
    ]


@pytest.mark.parametrize('change', [
    dict(id='replacement'),
    dict(eTag='*'),
    dict(parentReference=dict(driveId='other', id='parent42')),
    dict(remoteItem={}),
    dict(size=8),
    dict(lastModifiedDateTime='2026-12-10T09:10:20+00:00'),
])
def test_refuses_changed_or_cross_drive_target(monkeypatch, item, change):
    config, entry, metadata = item
    metadata.update(change)
    monkeypatch.setattr(onedrive_recycle, '_request', lambda *args: metadata)
    with pytest.raises(RuntimeError, match='changed'):
        onedrive_recycle.prepare_recycle(config, 'oc_fixture', entry.name, entry, Event())


def test_precondition_failure_is_not_retried_or_disclosed(monkeypatch, item):
    config, entry, metadata = item
    monkeypatch.setattr(onedrive_recycle, '_request', lambda *args: metadata)
    target = onedrive_recycle.prepare_recycle(config, 'oc_fixture', entry.name, entry, Event())
    monkeypatch.undo()
    calls = []

    class Opener:
        def open(self, request, timeout):
            calls.append((request.full_url, request.method, request.get_header('If-match')))
            raise HTTPError(request.full_url, 412, 'private provider reply', {}, BytesIO())

    monkeypatch.setattr(onedrive_recycle, 'build_opener', lambda *_: Opener())
    with pytest.raises(RuntimeError, match='changed') as error:
        onedrive_recycle.recycle(config, 'oc_fixture', target, Event())
    assert 'private provider reply' not in str(error.value)
    assert calls == [('https://graph.microsoft.com/v1.0/drives/Drive42/items/item42', 'DELETE', '"version-1"')]


def test_cancelled_confirmation_cannot_recycle(item):
    config, _, _ = item
    cancel = Event()
    cancel.set()
    with pytest.raises(Cancelled):
        onedrive_recycle.recycle(config, 'oc_fixture', None, cancel)
