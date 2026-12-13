"""Search and compare direct cloud locations using provider data."""
from dataclasses import dataclass
from pathlib import Path
import stat
import tempfile
import unicodedata

from . import (cloud_checksums, cloud_listing, cloud_read, cloud_readback, cloud_targets, cloud_trash,
               commander_tools, dropbox_exports, google_documents)
from .external_cloud import root_for
from .filesystem import remote_location
from .operations import SafetyError


@dataclass(frozen=True)
class CloudEntry:
    path: Path
    display_path: str
    profile_id: str
    scope: dict
    account: str
    stamp: tuple
    relative: str

    @property
    def name(self):
        return self.path.name


def profile_for(main, path):
    profile = cloud_trash.location(main, path)
    return profile if cloud_targets.supports_readback(profile) else None


def display_path(main, profile, path):
    relative = Path(path).relative_to(root_for(main, profile)).as_posix()
    return profile['name'] + ':/' + ('' if relative == '.' else relative)


def account_digest(scope):
    return cloud_trash.configuration_digest(Path(scope['config']), scope['remote'], scope['kind'], stable_access_token=True)


def search(main, profile, directory, query, hidden, sensitive, cancel, progress):
    hits, _ = scan(main, profile, directory, hidden, cancel, progress)
    return commander_tools.match_entries(hits, query, sensitive, cancel), []


def scan(main, profile, directory, hidden, cancel, progress):
    commander_tools.check(cancel)
    scope = cloud_trash.remote_scope(main, profile)
    account = account_digest(scope)
    location = cloud_trash.directory_scope(main, profile, directory, cancel)
    folder = location['folder']
    progress(0, display_path(main, profile, directory))
    rows = cloud_trash.fresh_rows(scope, folder, cancel, recursive=True)
    commander_tools.check(cancel)
    if len(rows) > cloud_trash.TREE_LIMIT:
        raise SafetyError(f'Limit: {cloud_trash.TREE_LIMIT:,} Einträge / entries')
    # A root without a provider ID still needs a parent node for tree validation.
    root = ['', location.get('folder_id'), True, -1, '', {}, '']
    tree = cloud_trash.selection_tree(root, rows, lambda: commander_tools.check(cancel), validate_stamp=lambda _: None)
    cloud_trash.verify_directory(location, cancel)
    current = profile_for(main, directory)
    if (current is None or current['id'] != profile['id'] or cloud_trash.remote_scope(main, current) != scope or
            account_digest(scope) != account):
        raise SafetyError(cloud_trash.CHANGED)
    hits = {}
    for relative, stamp in tree['stamps'].items():
        commander_tools.check(cancel)
        if relative == '.' or (not hidden and any(part.startswith('.') for part in relative.split('/'))):
            continue
        path = directory / relative
        remote_relative = '/'.join(filter(None, (folder, relative)))
        hits[relative] = CloudEntry(path, display_path(main, profile, path), profile['id'], scope, account,
                                    tuple(stamp[1:]), remote_relative)
    progress(len(hits), display_path(main, profile, directory))
    return hits, (account, location.get('folder_id'))


def matches_hit(main, entry, hit):
    profile = profile_for(main, entry.path)
    if (profile is None or profile['id'] != hit.profile_id or entry.path != hit.path or
            not entry.cloud_stamp or entry.cloud_stamp[1:] != hit.stamp):
        return False
    try:
        scope = cloud_trash.remote_scope(main, profile)
        return scope == hit.scope and account_digest(scope) == hit.account
    except SafetyError:
        return False


def folder_hit_listing(main, hit, hidden, cancel):
    from .online_ui import list_cloud, mount_profile

    directory = hit.path
    parent, _, name = hit.relative.rpartition('/')

    def verify():
        commander_tools.check(cancel)
        profile = profile_for(main, directory)
        if (profile is None or profile['id'] != hit.profile_id or
                cloud_trash.remote_scope(main, profile) != hit.scope or account_digest(hit.scope) != hit.account or
                tuple(cloud_trash.fresh_stamp(hit.scope, parent, name, cancel)) != hit.stamp or
                account_digest(hit.scope) != hit.account):
            raise SafetyError(cloud_trash.CHANGED)
        return profile

    profile = verify()
    root = root_for(main, profile)
    if not profile.get('external') and not remote_location(root):
        mount_profile(main, profile, cancel)
    rows = list_cloud(main, profile, directory, cancel, folder_id=hit.stamp[0])
    verify()
    return cloud_listing.CloudRows([entry for entry in rows if hidden or not entry.name.startswith('.')],
                                   getattr(rows, 'warning', ''))


def compare(main, left, right, hidden, cancel, progress):
    profiles = [profile_for(main, directory) for directory in (left, right)]
    scans, warnings, cloud_scans = [], [], []
    local_scans = []
    for directory, profile in zip((left, right), profiles, strict=True):
        if profile:
            entries, binding = scan(main, profile, directory, hidden, cancel, progress)
            cloud_scans.append((directory, profile, entries, binding))
        else:
            before = commander_tools.local_folder_version(directory)
            entries, errors = commander_tools.scan(directory, hidden, cancel, progress)
            local_scans.append((directory, before, entries))
            warnings.extend(errors)
        scans.append(entries)

    a, b = (normalized(entries) for entries in scans)
    rows, warnings = commander_tools.compare_rows(a, b, warnings, cancel, progress, version=version, contents=contents)
    for directory, profile, previous, binding in cloud_scans:
        if scan(main, profile, directory, hidden, cancel, progress) != (previous, binding):
            raise SafetyError(cloud_trash.CHANGED)
    for directory, before, entries in local_scans:
        commander_tools.verify_folders(directory, before, entries, cancel)
    return rows, warnings


def normalized(entries):
    paths = {}
    for path, entry in entries.items():
        key = unicodedata.normalize('NFC', path)
        if key in paths:
            raise SafetyError(f'Mehrdeutiger Pfad / Ambiguous path: {path}')
        paths[key] = entry
    return paths


def version(entry):
    if isinstance(entry, CloudEntry):
        kind = stat.S_IFDIR if entry.stamp[1] else stat.S_IFREG
        return kind, entry.stamp[2], entry.stamp
    return commander_tools.local_version(entry)


def contents(entry, cancel):
    if not isinstance(entry, CloudEntry):
        return commander_tools.local_content(entry, cancel)
    if digest := cloud_checksums.checksum_value(entry.stamp[4], 'sha256'):
        return bytes.fromhex(digest)
    scope = entry.scope
    if account_digest(scope) != entry.account:
        raise SafetyError(cloud_trash.CHANGED)

    def check():
        commander_tools.check(cancel)

    try:
        if dropbox_exports.is_export(scope, (entry.account, *entry.stamp)):
            version = dict(scope=scope, relative=entry.relative, stamp=[entry.account, *entry.stamp], external=False)
            with tempfile.TemporaryDirectory(prefix='opencommander-compare-document-') as temporary:
                target = cloud_read.download(version, Path(temporary) / 'export', cancel)
                proof = google_documents.snapshot(target, limit=cloud_read.PREVIEW_LIMIT, minimum=0, check=check)
            return bytes.fromhex(proof['sha256'])
        if scope['kind'] == 'drive' and entry.stamp[2] == -1:
            digest = cloud_trash.configuration_digest(Path(scope['config']), scope['remote'], scope['kind'])
            selection = dict(config=scope['config'], remote=scope['remote'], relative=entry.relative,
                             stamp=[digest, *entry.stamp])
            with tempfile.TemporaryDirectory(prefix='opencommander-compare-document-') as temporary:
                proof = google_documents.export(selection, Path(temporary) / 'export', cancel, check)
            return bytes.fromhex(proof['sha256'])
        return bytes.fromhex(cloud_readback.read_sha256(scope, entry.relative, check,
                                                       error='Cloud-Datei nicht lesbar / Could not read cloud file'))
    except cloud_listing.CloudError as error:
        raise SafetyError(str(error)) from error
