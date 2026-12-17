import os
import subprocess
import sys
import threading
import time

import pytest

from opencommander import provider_process


pytestmark = pytest.mark.skipif(sys.platform != 'linux', reason='Linux fork server')


@pytest.fixture
def provider_worker(monkeypatch):
    monkeypatch.setattr(provider_process, '_context', None)
    provider_process.initialize()


def test_provider_process_captures_output_and_exit_code(provider_worker):
    result = provider_process.run(
        [sys.executable, '-c', 'import os,sys; print(os.environ["QA_MESSAGE"]); print("stderr", file=sys.stderr); sys.exit(3)'],
        environment=dict(os.environ, QA_MESSAGE='provider output'), deadline=time.monotonic() + 5)
    assert (result.returncode, result.stdout.strip(), result.stderr.strip()) == (3, 'provider output', 'stderr')


def test_provider_process_times_out_and_accepts_another_request(provider_worker):
    with pytest.raises(subprocess.TimeoutExpired):
        provider_process.run([sys.executable, '-c', 'import time; time.sleep(30)'],
                             environment=os.environ.copy(), deadline=time.monotonic() + .5)
    result = provider_process.run([sys.executable, '-c', 'print("ignored")'],
                                  environment=os.environ.copy(), deadline=time.monotonic() + 5, capture=False)
    assert result.returncode == 0 and result.stdout is None and result.stderr is None


def test_provider_process_cancels_a_running_command(provider_worker, tmp_path):
    started = tmp_path / 'started'
    ended = tmp_path / 'ended'
    cancel = threading.Event()

    def cancel_after_start():
        deadline = time.monotonic() + 5
        while not started.exists() and time.monotonic() < deadline:
            time.sleep(.02)
        cancel.set()

    observer = threading.Thread(target=cancel_after_start)
    observer.start()
    try:
        with pytest.raises(RuntimeError, match='Cancelled'):
            provider_process.run(
                [sys.executable, '-c',
                 'import time,sys; from pathlib import Path; Path(sys.argv[1]).touch(); time.sleep(2); Path(sys.argv[2]).touch()',
                 str(started), str(ended)], environment=os.environ.copy(),
                deadline=time.monotonic() + 6, cancel=cancel)
        assert started.exists()
        assert not ended.exists()
    finally:
        observer.join()
