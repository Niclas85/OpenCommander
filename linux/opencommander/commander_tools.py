"""Bounded Commander tools shared by local paths and Linux provider mounts."""
import os
import re
import stat
import tempfile
import unicodedata
from dataclasses import dataclass
from pathlib import Path
from .filesystem import listing, remote_location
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
    root = Path(root)
    if is_link(root) or not root.is_dir():
        raise SafetyError('Kein Ordner oder symbolischer Link / Not a directory or symbolic link')
    result, warnings, queue = {}, [], [root]
    while queue:
        check(cancel)
        directory = queue.pop()
        progress(len(result), str(directory))
        try:
            entries = listing(directory, hidden, cancel=cancel)
        except OSError as error:
            warnings.append(f'{directory}: {error}')
            continue
        for entry in entries:
            check(cancel)
            if len(result) >= limit:
                raise SafetyError(f'Limit: {limit} Einträge / entries')
            result[str(entry.path.relative_to(root))] = entry
            if entry.error:
                warnings.append(f'{entry.path}: {entry.error}')
            elif entry.directory and not entry.link:
                queue.append(entry.path)
    return result, warnings


def search(root, query, hidden, sensitive, cancel, progress=lambda *args: None, limit=100000):
    entries, warnings = scan(root, hidden, cancel, progress, limit)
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
    return matches, warnings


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
    a, aw = scan(left, hidden, cancel, progress)
    b, bw = scan(right, hidden, cancel, progress)
    rows, warnings = [], aw + bw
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
                if l.error or r.error:
                    raise SafetyError(l.error or r.error)
                before_l, before_r = identity(l.path), identity(r.path)
                lt, rt = stat.S_IFMT(before_l[2]), stat.S_IFMT(before_r[2])
                if lt != rt:
                    equal = False
                elif stat.S_ISDIR(lt):
                    continue
                elif stat.S_ISLNK(lt):
                    equal = os.readlink(l.path) == os.readlink(r.path)
                elif stat.S_ISREG(lt):
                    equal = before_l[3] == before_r[3] and digest(l.path, cancel) == digest(r.path, cancel)
                else:
                    raise SafetyError('Nicht unterstützter Dateityp / Unsupported file type')
                if before_l != identity(l.path) or before_r != identity(r.path):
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


def rename_plan(paths, pattern='[N][E]', find='', replacement='', start=1, digits=3):
    paths = sorted(map(Path, paths), key=lambda path: path.name.casefold())
    if not paths or len(paths) > 10000 or start < 0 or not 1 <= digits <= 9:
        raise SafetyError('Ungültige Auswahl / Invalid selection or counter')
    result, seen = [], set()
    for number, path in enumerate(paths, start):
        before = identity(path)
        ext = '' if stat.S_ISDIR(before[2]) else path.suffix
        stem = path.name[:-len(ext)] if ext else path.name
        values = {'N': stem, 'E': ext, 'C': str(number).zfill(digits)}
        name = re.sub(r'\[([NEC])\]', lambda match: values[match[1]], pattern)
        if find:
            name = name.replace(find, replacement)
        from .platform_support import validate_component
        validate_component(name)
        if not name or name in ('.', '..') or any(c in name for c in '/\0:') or len(os.fsencode(name)) > 255:
            raise SafetyError(f'Ungültiger Name / Invalid name: {name}')
        destination = path.parent / name
        key = unicodedata.normalize('NFC', str(destination)).casefold()
        if key in seen:
            raise SafetyError(f'Doppeltes Ziel / Duplicate destination: {name}')
        seen.add(key)
        if name != path.name and not rename_history.destination_available(path, destination):
            raise SafetyError(f'Ziel belegt / Destination occupied: {name}')
        result.append(Rename(path, destination, before))
    return result


def rename_batch(engine, plan):
    engine.protect_state([path for row in plan for path in (row.source, row.destination)])
    for row in plan:
        engine.check_cancel()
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
