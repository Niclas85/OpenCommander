"""Read a non-downloadable Dropbox file by ID and verify the exported bytes."""
from contextlib import nullcontext
from datetime import datetime
from hashlib import sha256
from html import escape
import http.client
import json
import os
from pathlib import Path
import re
import shutil
import tempfile
import time

from . import cloud_checksums, cloud_targets, cloud_trash
from .operations import SafetyError, exists
from .platform_support import is_link


FAILED = 'Dropbox-Export fehlgeschlagen. / Could not export the Dropbox document.'
TOO_LARGE = 'Dropbox-Export überschreitet die zulässige Grösse. / Dropbox export is too large.'
FORMATS = {'html': 'html', 'md': 'markdown'}
COPY_REQUIRED = ('Dropbox-Export als Kopie übertragen. Enthaltene Paper-Originale bleiben in Dropbox. / '
                 'Copy the Dropbox export. The original Paper documents stay in Dropbox.')


def is_export(scope, stamp):
    return scope['kind'] == 'dropbox' and stamp[2] is False and stamp[3] == -1


def export_item(session, row, export_format):
    from .dropbox_batch_rename import metadata

    if (not isinstance(row, dict) or row.get('.tag') not in (None, 'file') or
            row.get('is_downloadable') is not False or row.get('symlink_info') is not None):
        raise SafetyError(cloud_trash.CHANGED)
    export_info = row.get('export_info')
    if not isinstance(export_info, dict) or not isinstance(options := export_info.get('export_options') or [], list):
        raise SafetyError(FAILED)
    if not export_format or export_format not in [export_info.get('export_as'), *options]:
        raise SafetyError(cloud_trash.CHANGED)
    item = metadata(dict(row, **{'.tag': 'file'}))
    session.require_location(item, item['name'])
    return item


def observe(session, row, name, stamp):
    suffix = Path(name).suffix.removeprefix('.')
    export_format = FORMATS.get(suffix)
    item = export_item(session, row, export_format)
    if item['id'] != stamp[1] or item['name'].removesuffix('.paper') + '.' + suffix != name:
        raise SafetyError(cloud_trash.CHANGED)
    if stamp[4]:
        try:
            matches = datetime.fromisoformat(stamp[4]) == datetime.fromisoformat(item['modified'])
        except (TypeError, ValueError):
            matches = False
        if not matches:
            raise SafetyError(cloud_trash.CHANGED)
    return item, export_format


def request(session, item, export_format, target, limit, check, report, verify_metadata, *, on_chunk=None):
    arguments = {'path': item['id'], 'export_format': export_format}
    headers = {'Authorization': 'Bearer ' + session.token, 'Dropbox-API-Arg': json.dumps(arguments)}
    if session.root:
        headers['Dropbox-API-Path-Root'] = json.dumps(session.root, separators=(',', ':'))
    connection = http.client.HTTPSConnection('content.dropboxapi.com', timeout=12)
    try:
        check()
        connection.request('POST', '/2/files/export', headers=headers)
        response = connection.getresponse()
        if response.status != 200:
            raise SafetyError(FAILED)
        metadata = response.getheader('Dropbox-API-Result', '')
        if len(metadata) > 32768:
            raise SafetyError(FAILED)
        result = json.loads(metadata)
        verify_metadata(result['file_metadata'])
        exported = result['export_metadata']
        size = exported['size']
        provider_hash = exported.get('export_hash')
        expected = cloud_checksums.checksum_value({'DropboxHash': provider_hash}, 'dropbox')
        if type(size) is not int or size < 0 or (provider_hash is not None and not expected):
            raise SafetyError(FAILED)
        if size > limit:
            raise SafetyError(TOO_LARGE)
        digest = cloud_checksums.new_digest('dropbox')
        total = 0
        report(0, size)
        with (nullcontext() if target is None else target.open('xb')) as output:
            while True:
                check()
                block = response.read(min(256 * 1024, size - total + 1))
                if not block:
                    break
                total += len(block)
                if total > size:
                    raise SafetyError(FAILED)
                digest.update(block)
                if on_chunk is not None:
                    on_chunk(block)
                if output is not None:
                    output.write(block)
                report(total, size)
            observed = digest.hexdigest()
            if total != size or (expected is not None and observed != expected):
                raise SafetyError(FAILED)
            if output is not None:
                output.flush()
                os.fsync(output.fileno())
        return observed
    except (OSError, ValueError, KeyError, TypeError, AttributeError, http.client.HTTPException):
        raise SafetyError(FAILED) from None
    finally:
        connection.close()


def content_digest(session, item, export_format, *, on_chunk=None, transition_names=()):
    from .cloud_read import PREVIEW_LIMIT

    def verify(row, *, from_export=False):
        observed = export_item(session, row, export_format)
        expected = item
        if transition_names:
            # The export endpoint can report a previous step of the same
            # rename. The metadata endpoint must still confirm the current name.
            expected = dict(item, modified=observed['modified'], rev=observed['rev'])
            if from_export and observed['name'] in transition_names:
                expected.update(name=observed['name'], path=observed['path'])
        if observed != expected:
            raise SafetyError(cloud_trash.CHANGED)

    digest = request(session, item, export_format, None, PREVIEW_LIMIT, session.check, lambda *_: None,
                     lambda row: verify(row, from_export=True), on_chunk=on_chunk)
    verify(session.fetch('files/get_metadata', {'path': item['id']}))
    return digest


class PaperTitleDigest:
    """Hash the same export bytes with just the initial Paper heading replaced."""

    def __init__(self, export_format, old, new):
        self.export_format = export_format
        def encode(title):
            return title.encode() if export_format == 'markdown' else escape(title, quote=False).encode()

        self.old = {encode(title) for title in old}
        self.new = encode(new)
        self.prefix = b''
        self.digest = None

    def update(self, block):
        if self.prefix is None:
            if self.digest is not None:
                self.digest.update(block)
            return
        data = self.prefix + block
        separator = b'\n' if self.export_format == 'markdown' else b'</div>'
        heading, found, rest = data.partition(separator)
        if not found and len(data) < 4096:
            self.prefix = data
            return
        self.prefix = None
        if not found or len(heading) > 4096:
            return
        if self.export_format == 'markdown':
            prefix, suffix = b'# ', b''
        else:
            style = re.match(rb'<div dir="auto" style="[^"]*\bfont-size: 40px;[^"]*" class="ace-line "><span>',
                             heading)
            if not style:
                return
            prefix, suffix = style[0], b'</span>'
        heading_end = len(heading) - len(suffix)
        if heading.startswith(prefix) and heading.endswith(suffix) and heading[len(prefix):heading_end] in self.old:
            self.digest = cloud_checksums.new_digest('dropbox')
            self.digest.update(prefix + self.new + suffix + found + rest)


def rename_proof(session, item, export_format, name):
    old = item['name'].removesuffix('.paper')
    new = name.removesuffix('.paper')
    title = PaperTitleDigest(export_format, [old], new)
    normalized = PaperTitleDigest(export_format, [old], '')

    def update(block):
        title.update(block)
        normalized.update(block)

    proof = dict(format=export_format, digest=content_digest(session, item, export_format, on_chunk=update))
    if title.digest is not None:
        proof['renamed_heading_digest'] = title.digest.hexdigest()
    if cloud_targets.key(old) == cloud_targets.key(new) and normalized.digest is not None:
        proof['normalized_heading_digest'] = normalized.digest.hexdigest()
    return proof


def verify_rename_export(session, item, tree, names, *, in_transition):
    export_format = tree['format']
    heading = PaperTitleDigest(export_format, [name.removesuffix('.paper') for name in names], '')
    digest = content_digest(session, item, export_format, on_chunk=heading.update,
                            transition_names=names if in_transition else ())
    if heading.digest is None or heading.digest.hexdigest() != tree['normalized_heading_digest']:
        raise SafetyError(cloud_trash.CHANGED)
    return digest


def source(version, check):
    from .dropbox_batch_rename import Session

    parent, _, name = version['relative'].rpartition('/')
    stamp = version['stamp']
    session = Session(dict(version['scope'], folder=parent), check)
    data = {'path': stamp[1]}

    def inspect(row):
        return observe(session, row, name, stamp)

    return session, data, inspect


def download(version, target, *, limit, check, report, confirm):
    from .operations import rename_new

    session, data, inspect = source(version, check)
    before, export_format = inspect(session.fetch('files/get_metadata', data))

    def verify(row):
        if inspect(row) != (before, export_format):
            raise SafetyError(cloud_trash.CHANGED)

    with tempfile.TemporaryDirectory(dir=target.parent, prefix='.dropbox-export-') as staging:
        payload = Path(staging) / 'payload'
        request(session, before, export_format, payload, limit, check, report, verify)
        verify(session.fetch('files/get_metadata', data))
        confirm()
        rename_new(payload, target)
    return before['rev']


def job_directory(engine, job):
    identifier = job['id']
    if not re.fullmatch(r'[a-f0-9]{32}', identifier):
        raise SafetyError(FAILED)
    base = engine.state_dir / 'dropbox-exports'
    directory = base / identifier
    if is_link(base) or is_link(directory):
        raise SafetyError(FAILED)
    return directory


def job_file(engine, job, index, relative):
    from .google_documents import tree_export_key

    key = tree_export_key(index, relative)
    return job_directory(engine, job) / key, job.get('dropbox_exports', {}).get(key)


def prepare_job_file(engine, job, index, relative, version):
    from . import cloud_read, google_documents

    target, proof = job_file(engine, job, index, relative)
    if proof is not None:
        return proof['size']
    target.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    if exists(target):
        if is_link(target) or not target.is_file():
            raise SafetyError(FAILED)
        target.unlink()
    deadline = time.monotonic() + 900

    def check():
        engine.check_cancel()
        if time.monotonic() >= deadline:
            raise SafetyError(cloud_read.DOWNLOAD_TIMEOUT)

    def confirm():
        check()
        cloud_read.verify_version(version, engine.cancel, deadline=deadline)
        check()

    confirm()
    revision = download(version, target, limit=cloud_read.PREVIEW_LIMIT, check=check, confirm=confirm,
                        report=lambda *_: engine.report_transfer('exporting', Path(version['relative']).name))
    proof = google_documents.snapshot(target, limit=cloud_read.PREVIEW_LIMIT, minimum=0,
                                      check=engine.check_cancel, error=FAILED)
    job.setdefault('dropbox_exports', {})[target.name] = dict(proof, revision=revision)
    engine.transfers.save(job)
    return proof['size']


def verify_job_file(engine, job, index, relative, version, *, recheck_export=False):
    _, proof = job_file(engine, job, index, relative)
    if not proof:
        raise SafetyError(FAILED)
    session, data, inspect = source(version, engine.check_cancel)
    item, export_format = inspect(session.fetch('files/get_metadata', data))
    if item['rev'] != proof['revision']:
        raise SafetyError(cloud_trash.CHANGED)
    if recheck_export:
        # An edit can reach Paper exports before Dropbox changes the file revision.
        current = sha256()
        content_digest(session, item, export_format, on_chunk=current.update)
        if current.hexdigest() != proof['sha256']:
            raise SafetyError(cloud_trash.CHANGED)


def clean_job(engine, job):
    if not any(version['scope']['kind'] == 'dropbox' for version in job.get('cloud_sources', {}).values()):
        return
    directory = job_directory(engine, job)
    if directory.exists():
        shutil.rmtree(directory)
