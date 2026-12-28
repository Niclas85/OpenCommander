"""Bounded Commander tools shared by local paths and Linux provider mounts."""
import os
import re
import stat
import sys
import tempfile
import unicodedata
from dataclasses import dataclass
from pathlib import Path
from .filesystem import FolderListingChanged, folder_version, listing, remote_location
from .media_fetch import checksum
from .operations import SafetyError, Cancelled, rename_new
from .platform_support import is_link, native_path
from .rename_history import identity
from . import rename_history


def check(cancel):
    if cancel.is_set():
        raise Cancelled('Abgebrochen / Cancelled')


def search_directory(value):
    from .desktop import absolute_location_argument
    try:
        return absolute_location_argument(value)
    except ValueError as error:
        raise SafetyError('Absoluten Suchpfad, ~/… oder file:-URL angeben / Use an absolute search path, ~/… or a file URL') from error


def scan(root, hidden, cancel, progress=lambda *args: None, limit=100000):
    check(cancel)
    root = Path(root)
    remote = remote_location(root)
    root_proof = None if remote else folder_version(root)
    if (remote and (is_link(root) or not root.is_dir())) or (not remote and root_proof is None):
        raise SafetyError('Kein Ordner oder symbolischer Link / Not a directory or symbolic link')
    result, warnings, queue = {}, [], [(root, root_proof)]
    while queue:
        check(cancel)
        directory, expected = queue.pop()
        progress(len(result), str(directory))
        try:
            entries = listing(directory, hidden, cancel=cancel, folder_proof=expected)
        except OSError as error:
            warnings.append(f'{directory}: {error}')
            continue
        for entry in entries:
            check(cancel)
            if len(result) >= limit:
                raise SafetyError(f'Limit: {limit} Einträge / entries')
            result[entry.path.relative_to(root).as_posix()] = entry
            if entry.error:
                warnings.append(f'{entry.path}: {entry.error}')
            elif entry.directory and not entry.link:
                queue.append((entry.path, entry.folder_stamp))
    return result, warnings


def search(root, query, hidden, sensitive, cancel, progress=lambda *args: None, limit=100000):
    before = local_folder_version(root)
    entries, warnings = scan(root, hidden, cancel, progress, limit)
    matches = match_entries(entries, query, sensitive, cancel)
    # Windows DirEntry.stat omits inode and device IDs. Probe only matching
    # local files rather than adding a stat call for every displayed entry.
    unstamped = [entry for entry in matches if not (entry.file_stamp or entry.directory or entry.link or entry.error)]
    if unstamped and not remote_location(root):
        for entry in unstamped:
            capture_search_stamp(entry, cancel, remote=False)
    verify_folders(root, before, entries, cancel)
    return matches, warnings


def local_folder_version(path):
    return None if remote_location(path) else folder_version(path)


def verify_folders(root, before, entries, cancel):
    check(cancel)
    if before is not None and folder_version(root) != before:
        raise FolderListingChanged(root)
    for entry in entries.values():
        if entry.folder_stamp is not None:
            check(cancel)
            if folder_version(entry.path) != entry.folder_stamp:
                raise FolderListingChanged(entry.path)


def capture_search_stamp(entry, cancel, *, remote):
    from .desktop import preview_source_stamp

    check(cancel)
    proof = preview_source_stamp(entry.path, cancel, remote=remote)
    if proof and proof[2] == stat.S_IFREG:
        entry.file_stamp = tuple(proof)


def match_entries(entries, query, sensitive, cancel):
    query = unicodedata.normalize('NFC', query)
    expression = re.escape(query).replace(r'\*', '.*').replace(r'\?', '.')
    if '*' in query or '?' in query:
        expression = '^' + expression + '$'
    pattern = re.compile(expression, 0 if sensitive else re.IGNORECASE)
    matches = []
    for _, entry in sorted(entries.items()):
        check(cancel)
        if pattern.search(unicodedata.normalize('NFC', entry.name)):
            matches.append(entry)
    return matches


def digest(path, cancel):
    source = native_path(path)
    if not remote_location(path):
        return checksum(source, check=lambda: check(cancel))
    from .desktop import read_only_helper
    with tempfile.TemporaryDirectory(prefix='opencommander-compare-') as directory:
        heartbeat = Path(directory) / 'progress'
        heartbeat.touch()
        request = {'action': 'sha256', 'source': os.fspath(source), 'heartbeat': str(heartbeat)}
        response = read_only_helper('media_fetch', request, cancel, timeout=30, heartbeat=heartbeat)
    try:
        value = bytes.fromhex(response['sha256'])
    except (KeyError, TypeError, ValueError) as error:
        raise SafetyError('Ungültige Prüfsumme / Invalid checksum') from error
    if len(value) != 32:
        raise SafetyError('Ungültige Prüfsumme / Invalid checksum')
    return value


def compare(left, right, hidden, cancel, progress=lambda *args: None):
    before_left, before_right = local_folder_version(left), local_folder_version(right)
    a, aw = scan(left, hidden, cancel, progress)
    b, bw = scan(right, hidden, cancel, progress)
    rows, warnings = compare_rows(a, b, aw + bw, cancel, progress)
    return verify_compare_result(rows, warnings, [(left, before_left, a), (right, before_right, b)],
                                 hidden, cancel, progress)


def verify_compare_result(rows, warnings, paths, hidden, cancel, progress):
    unverified = []
    for directory, before, entries in paths:
        if before is not None:
            verify_folders(directory, before, entries, cancel)
            continue
        if not sys.platform.startswith('linux'):
            continue
        check(cancel)
        if not remote_location(directory):
            raise FolderListingChanged(directory)
        observed, observed_warnings = scan(directory, hidden, cancel, progress)
        if observed.keys() != entries.keys():
            raise FolderListingChanged(directory)
        for relative, old in entries.items():
            check(cancel)
            new = observed[relative]
            if old != new or old.mounted_folder_stamp != new.mounted_folder_stamp or old.file_stamp != new.file_stamp:
                raise FolderListingChanged(old.path if old.directory else old.path.parent)
        # Filesystem metadata can be cached across a remote folder replacement.
        # Matching bytes are evidence about content, not about folder identity.
        warnings = list(dict.fromkeys([*warnings, *observed_warnings]))
        unverified.append(directory)
    if unverified:
        rows = [(name, 'content_matches' if state == 'equal' else state, detail) for name, state, detail in rows]
        warnings += [f'{path}: Ordneridentität am Online-Mount nicht bestätigt / Mounted folder identity unverified'
                     for path in unverified]
    check(cancel)
    return rows, warnings


def local_version(entry):
    proof = identity(entry.path)
    return stat.S_IFMT(proof[2]), proof[3], proof


def local_content(entry, cancel):
    return digest(entry.path, cancel)


def compare_rows(a, b, warnings, cancel, progress, *, version=local_version, contents=local_content):
    rows = []
    for number, name in enumerate(sorted(a.keys() | b.keys())):
        check(cancel)
        progress(number, name)
        if name not in a:
            rows.append((name, 'right', ''))
        elif name not in b:
            rows.append((name, 'left', ''))
        else:
            l, r = a[name], b[name]
            try:
                error = getattr(l, 'error', '') or getattr(r, 'error', '')
                if error:
                    raise SafetyError(error)
                before_l, before_r = version(l), version(r)
                lt, size_l, _ = before_l
                rt, size_r, _ = before_r
                if lt != rt:
                    equal = False
                elif stat.S_ISDIR(lt):
                    continue
                elif stat.S_ISLNK(lt):
                    equal = os.readlink(l.path) == os.readlink(r.path)
                elif stat.S_ISREG(lt):
                    equal = (size_l == size_r or min(size_l, size_r) < 0) and contents(l, cancel) == contents(r, cancel)
                else:
                    raise SafetyError('Nicht unterstützter Dateityp / Unsupported file type')
                if before_l != version(l) or before_r != version(r):
                    raise SafetyError('Datei während Vergleich geändert / File changed during comparison')
                rows.append((name, 'equal' if equal else 'different', ''))
            except (OSError, SafetyError) as error:
                check(cancel)
                rows.append((name, 'unreadable', str(error)))
                warnings.append(f'{name}: {error}')
    return rows, warnings


@dataclass(frozen=True)
class Rename:
    source: Path
    destination: Path
    identity: tuple


def local_rename_entry(path):
    proof = identity(path)
    return stat.S_ISDIR(proof[2]), proof


def rename_order(paths):
    from PySide6.QtCore import QCollator, QLocale, Qt

    locale = QLocale.system()
    collator = QCollator(QLocale('en_US') if locale.language() == QLocale.Language.C else locale)
    collator.setCaseSensitivity(Qt.CaseInsensitive)
    collator.setNumericMode(True)
    paths = sorted(map(Path, paths), key=str)
    if collator.compare('a2', 'a10') < 0:
        return sorted(paths, key=lambda path: collator.sortKey(unicodedata.normalize('NFC', path.name)))

    def numeric_key(path):
        parts = re.split(r'(\d+)', unicodedata.normalize('NFC', path.name).casefold())
        return tuple(int(part) if index % 2 else part for index, part in enumerate(parts))

    return sorted(paths, key=numeric_key)


def rename_plan(paths, pattern='[N][E]', find='', replacement='', start=1, digits=3, *,
                inspect=local_rename_entry, available=rename_history.destination_available, cancel=None):
    paths = list(paths)
    if len(paths) > 10000:
        raise SafetyError('Maximal 10.000 Einträge pro Mehrfach-Umbenennung. / '
                          'Select at most 10,000 entries for a batch rename.')
    if not paths or start < 0 or not 1 <= digits <= 9:
        raise SafetyError('Ungültige Auswahl / Invalid selection or counter')
    result, seen = [], set()
    from .platform_support import local_name_budget, validate_component
    budgets = {}
    for number, path in enumerate(rename_order(paths), start):
        if cancel is not None:
            check(cancel)
        directory, before = inspect(path)
        ext = '' if directory else path.suffix
        stem = path.name[:-len(ext)] if ext else path.name
        values = {'N': stem, 'E': ext, 'C': str(number).zfill(digits)}
        name = re.sub(r'\[([NEC])\]', lambda match: values[match[1]], pattern)
        if find:
            name = name.replace(find, replacement)
        if path.parent not in budgets:
            budgets[path.parent] = local_name_budget(path.parent) if inspect is local_rename_entry else None
        budget = budgets[path.parent]
        validate_component(name, budget=budget)
        if (not name or name in ('.', '..') or any(c in name for c in '/\0:') or
                (not budget and len(os.fsencode(name)) > 255)):
            raise SafetyError(f'Ungültiger Name / Invalid name: {name}')
        destination = path.parent / name
        key = unicodedata.normalize('NFC', str(destination)).casefold()
        if key in seen:
            raise SafetyError(f'Doppeltes Ziel / Duplicate destination: {name}')
        seen.add(key)
        if name != path.name and not available(path, destination):
            raise SafetyError(f'Ziel belegt / Destination occupied: {name}')
        result.append(Rename(path, destination, before))
    return result


def rename_batch(engine, plan):
    from .platform_support import local_name_budget, validate_component
    budgets = {}
    engine.protect_state([path for row in plan for path in (row.source, row.destination)])
    for row in plan:
        engine.check_cancel()
        parent = row.destination.parent
        if parent not in budgets:
            budgets[parent] = local_name_budget(parent)
        validate_component(row.destination.name, budget=budgets[parent])
        if (identity(row.source) != row.identity or
                (row.source.name != row.destination.name and not rename_history.destination_available(row.source, row.destination))):
            raise SafetyError(f'Vorschau veraltet / Preview is stale: {row.source}')
    operation = engine.begin('multi_rename')
    try:
        for row in plan:
            engine.check_cancel()
            if row.source.name == row.destination.name:
                continue
            stage, record = rename_history.prepare(engine, operation, row.source, row.destination, row.identity)
            if identity(row.source) != row.identity:
                raise SafetyError(f'Quelle geändert / Source changed: {row.source}')
            rename_history.move_entry(row.source, row.destination, stage, rename_new, engine.check_cancel)
            rename_history.commit(engine, record, row.destination)
    except Exception:
        for record in reversed(list(operation['records'])):
            try:
                rename_history.restore(engine, operation, record, rename_new)
            except (OSError, SafetyError):
                # Retain the recovery record and precise destination for later undo.
                pass
        raise
    finally:
        engine.finish(operation)
