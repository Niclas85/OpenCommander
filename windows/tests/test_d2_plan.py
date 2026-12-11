import _winapi
import json
import os
from pathlib import Path
import subprocess
import sys

import pytest


PLANNER = Path(__file__).with_name('acceptance_disk_d2.py')


def invoke(volume, output, fixture_root, *flags):
    return subprocess.run(
        [sys.executable, str(PLANNER), '--volume', str(volume), '--output', str(output),
         '--fixture-root', str(fixture_root), *flags],
        check=False, capture_output=True, encoding='utf-8',
        env={**os.environ, 'PYTHONUTF8': '1'},
    )


def test_d2_plan_preserves_owned_physical_and_junction_paths(tmp_path):
    root = tmp_path / 'owned fixture'
    volume = root / 'volume'
    volume.mkdir(parents=True)
    alias = root / 'volume alias'
    _winapi.CreateJunction(str(volume), str(alias))
    output = alias / 'new report' / 'results'

    direct = invoke(volume, output, root, '--plan-only')
    joined = invoke(alias, output, root, '--plan-only')
    assert direct.returncode == joined.returncode == 0, (direct.stderr, joined.stderr)
    physical, aliased = map(json.loads, (direct.stdout, joined.stdout))
    assert aliased['volume'] == physical['volume'] == str(volume.resolve())
    assert aliased['output'] == physical['output'] == str(volume.resolve() / 'new report' / 'results')
    assert aliased['required_bytes'] == physical['required_bytes'] == int(17.5 * 1024**3)
    assert not list(volume.iterdir())


@pytest.mark.parametrize('role', ('volume', 'output', 'dangling-output'))
def test_d2_refuses_junction_outside_fixture_before_writing(tmp_path, role):
    root = tmp_path / 'owned'
    root.mkdir()
    outside = tmp_path / 'owned-neighbour'
    outside.mkdir()
    alias = root / 'escape'
    _winapi.CreateJunction(str(outside), str(alias))
    if role == 'dangling-output':
        outside.rmdir()
    volume = alias if role == 'volume' else root
    output = root / 'reports' if role == 'volume' else alias / 'reports'

    result = invoke(volume, output, root)

    assert result.returncode == 2
    label = 'volume' if role == 'volume' else 'output'
    assert f'{label} resolves outside the fixture root' in result.stderr
    assert set(root.iterdir()) == {alias}
    assert not outside.exists() or not list(outside.iterdir())
