"""Opt-in D2 run. Writes approximately 14 GiB to a new test directory."""
import argparse
from concurrent.futures import ThreadPoolExecutor, as_completed
import hashlib
import json
from pathlib import Path
import shutil
import sys
import time
import uuid


def hashes(root):
    results = {}
    for path in root.rglob('*'):
        if path.is_file():
            with path.open('rb') as stream:
                results[path.relative_to(root).as_posix()] = hashlib.file_digest(stream, 'sha256').hexdigest()
    return results


def plan(volume, output, fixture_root=None):
    volume = volume.resolve(strict=True)
    if not volume.is_dir():
        raise ValueError(f'D2 volume is not a directory: {volume}')
    output = output.resolve()
    if output.exists() and not output.is_dir():
        raise ValueError(f'D2 output is not a directory: {output}')
    if fixture_root is not None:
        fixture_root = fixture_root.resolve(strict=True)
        if not fixture_root.is_dir():
            raise ValueError(f'D2 fixture root is not a directory: {fixture_root}')
        for label, path in (('volume', volume), ('output', output)):
            if not path.is_relative_to(fixture_root):
                raise ValueError(f'D2 {label} resolves outside the fixture root: {path}')
    free = shutil.disk_usage(volume).free
    required = int(17.5 * 1024**3)
    return dict(volume=str(volume), output=str(output), free_bytes=free,
                required_bytes=required, enough_space=free >= required)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--volume', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--fixture-root', type=Path,
                        help='Require both paths to resolve within this existing test root')
    parser.add_argument('--plan-only', action='store_true',
                        help='Print resolved paths and available space without creating test data')
    args = parser.parse_args()
    try:
        planned = plan(args.volume, args.output, args.fixture_root)
    except (OSError, RuntimeError, ValueError) as error:
        parser.error(str(error))
    if args.plan_only:
        print(json.dumps(planned, indent=2))
        return
    if not planned['enough_space']:
        raise SystemExit('D2 requires at least 17.5 GiB free')

    volume = Path(planned['volume'])
    output = Path(planned['output'])
    free = planned['free_bytes']
    sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'linux'))
    from opencommander.operations import Cancelled, FileEngine
    from opencommander.transfer_store import guards_for, mount_identity

    root = volume / ('OpenCommander-QA-D2-' + uuid.uuid4().hex)
    root.mkdir()
    output.mkdir(parents=True, exist_ok=True)
    report = dict(status='running', folder=str(root), volume=mount_identity(root),
                  free_before=free, jobs=[])
    started = time.monotonic()

    def save():
        (output / 'result.json').write_text(json.dumps(report, indent=2), encoding='utf-8')

    def run(index):
        fixture = root / str(index)
        source = fixture / 'source'
        target = fixture / 'target'
        source.mkdir(parents=True)
        target.mkdir()
        for group in range(20):
            directory = source / f'Grüße-{group}'
            directory.mkdir()
            for number in range(250):
                (directory / f'{number}.txt').write_text(f'{index} {group} {number}', encoding='utf-8')
        # Four files of 1.75 GiB each give 7 GiB before copying.
        with (source / 'large.bin').open('xb') as stream:
            for block in range(1792):
                seed = f'{index}:{block}'.encode('ascii')
                stream.write(hashlib.shake_256(seed).digest(1024**2))

        engine = FileEngine(output / f'state-{index}')
        transfer = engine.transfers.create([source], target, 'keep', guards_for([source, target]))

        def pause_after_write(count, name):
            if name == 'large.bin' and count >= 32 * 1024**2:
                engine.pause.set()
                engine.cancel.set()

        engine.progress = pause_after_write
        try:
            engine.transfer([source], target, job_id=transfer['id'])
        except Cancelled:
            pass
        else:
            raise AssertionError('Expected a pause during the large file')
        assert engine.transfers.get(transfer['id'])['status'] == 'paused'
        assert not (target / source.name).exists()
        engine = FileEngine(engine.state_dir)
        engine.transfer([source], target, job_id=transfer['id'])
        assert not engine.transfers.jobs()
        original = hashes(source)
        assert len(original) == 5001 and original == hashes(target / source.name)
        return dict(job=transfer['id'], files=len(original), large_bytes=(source / 'large.bin').stat().st_size,
                    large_sha256=original['large.bin'], history_entries=len(engine.history))

    save()
    try:
        with ThreadPoolExecutor(max_workers=2) as pool:
            for future in as_completed([pool.submit(run, index) for index in range(4)]):
                report['jobs'].append(future.result())
                save()
        assert all(job['history_entries'] == 1 for job in report['jobs'])
        report['status'] = 'passed'
    except Exception as error:
        report.update(status='failed', error=str(error))
        raise
    finally:
        report['elapsed_seconds'] = round(time.monotonic() - started, 2)
        try:
            report['free_after'] = shutil.disk_usage(volume).free
        except OSError:
            report['free_after'] = None
        save()


if __name__ == '__main__':
    main()
