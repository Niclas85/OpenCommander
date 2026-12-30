"""Opt-in exFAT -> NTFS acceptance using fresh, synthetic files only."""
from hashlib import sha256
import json
import os
from pathlib import Path
import sys
from uuid import uuid4

from opencommander.operations import Cancelled, FileEngine, SafetyError
from opencommander.transfer_store import guards_for, mount_identity


def digest(path):
    return sha256(path.read_bytes()).hexdigest()


def exercise(usb, local, change):
    source = usb / change
    dest = local / change
    state = local / (change + '-profile')
    (source / 'Sub').mkdir(parents=True)
    dest.mkdir()
    sample = source / 'Sub' / 'Grüsse.txt'
    sample.write_bytes(b'OpenCommander QA 730')
    (source / 'control.txt').write_bytes(b'Control')
    expected = {f.relative_to(source).as_posix(): digest(f) for f in source.rglob('*.txt')}
    engine = FileEngine(state)
    job = engine.transfers.create([source], dest, 'keep', guards_for([source, dest]),
                                  early_folder_copy=True, extra_ntfs_checks=True)

    def stop_after_data(event):
        if event['files_done'] == len(expected) and event['phase'] == 'copying':
            engine.pause.set()
            engine.cancel.set()

    engine.metrics_report = stop_after_data
    try:
        engine.transfer([], dest, job_id=job['id'])
    except Cancelled:
        pass
    else:
        raise AssertionError('Did not pause')
    assert not (dest / change).exists()
    restored = FileEngine(state)
    assert restored.transfers.completed_totals(job['id'])[0][1] == len(expected)
    if change == 'source':
        before = sample.stat()
        sample.write_bytes(b'OpenCommander QA 731')
        os.utime(sample, ns=(before.st_atime_ns, before.st_mtime_ns))
        assert sample.stat().st_mtime_ns == before.st_mtime_ns
    elif change == 'target':
        publish = restored.publish

        def alter_published(stage, target, *args):
            backup = publish(stage, target, *args)
            (target / 'Sub' / sample.name).write_bytes(b'OpenCommander QA 731')
            return backup

        restored.publish = alter_published
    events = []
    restored.metrics_report = events.append
    result = dict(case=change, job=job['id'], original=expected)
    try:
        restored.transfer([], dest, job_id=job['id'])
    except SafetyError as error:
        assert change != 'unchanged'
        assert restored.transfers.get(job['id'])['status'] == 'blocked'
        result.update(status='blocked as expected', reason=type(error).__name__,
                      changed_digest=digest(sample if change == 'source' else dest / change / 'Sub' / sample.name))
    else:
        assert change == 'unchanged'
        actual = {f.relative_to(dest / change).as_posix(): digest(f) for f in (dest / change).rglob('*.txt')}
        assert expected == actual
        assert any(e.get('resume_files_checked') == len(expected) for e in events)
        result.update(status='verified', destination=actual)
    print(json.dumps(result, ensure_ascii=False), flush=True)


if __name__ == '__main__':
    usb_base, local_base = [Path(arg).resolve(strict=True) for arg in sys.argv[1:]]
    if not __debug__ or mount_identity(usb_base)['filesystem'].lower() != 'exfat' or (
            mount_identity(local_base)['filesystem'].lower() != 'ntfs'):
        raise SystemExit('Requires exFAT source and NTFS destination with assertions enabled')
    name = 'QA730-' + uuid4().hex[:10]
    usb, local = usb_base / name, local_base / name
    usb.mkdir()
    local.mkdir()
    print(name, flush=True)
    for case in ('unchanged', 'source', 'target'):
        exercise(usb, local, case)
