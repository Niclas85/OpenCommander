"""Start provider commands outside the GUI process's FUSE file descriptors."""
import multiprocessing
import subprocess
import sys
import time


_context = None


def _ready():
    pass


def initialize():
    global _context
    if sys.platform != 'linux' or _context is not None:
        return
    context = multiprocessing.get_context('forkserver')
    # Start the fork server and resource tracker before any transfer opens a
    # FUSE file. Closing an inherited FUSE descriptor during exec can wait on
    # a read in the GUI, even when that descriptor is marked close-on-exec.
    probe = context.Process(target=_ready)
    probe.start()
    try:
        probe.join(8)
        if probe.is_alive():
            probe.terminate()
            probe.join()
        if probe.exitcode:
            raise OSError('Provider command helper did not start')
    finally:
        probe.close()
    _context = context


def _execute(channel, command, environment, deadline, capture):
    with channel:
        try:
            with subprocess.Popen(command, stdin=subprocess.DEVNULL,
                                  stdout=subprocess.PIPE if capture else subprocess.DEVNULL,
                                  stderr=subprocess.PIPE if capture else subprocess.DEVNULL,
                                  text=capture, env=environment) as process:
                try:
                    while not channel.poll():
                        remaining = deadline - time.monotonic()
                        if remaining <= 0:
                            channel.send(('timeout',))
                            return
                        try:
                            output, errors = process.communicate(timeout=min(.1, remaining))
                        except subprocess.TimeoutExpired:
                            continue
                        channel.send(('finished', process.returncode, output, errors))
                        return
                finally:
                    if process.poll() is None:
                        process.kill()
                        process.communicate()
        except (BrokenPipeError, EOFError):
            pass
        except (OSError, UnicodeError):
            channel.send(('failed',))


def run(command, *, environment, deadline, cancel=None, capture=True):
    """Return None outside the initialized Linux GUI so existing callers can launch directly."""
    if _context is None:
        return None
    if cancel is not None and cancel.is_set():
        raise RuntimeError('Abgebrochen / Cancelled')
    channel, worker_channel = _context.Pipe()
    with channel, worker_channel:
        process = _context.Process(target=_execute, args=(worker_channel, command, environment, deadline, capture))
        process.start()
        worker_channel.close()
        try:
            while True:
                if cancel is not None and cancel.is_set():
                    raise RuntimeError('Abgebrochen / Cancelled')
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise subprocess.TimeoutExpired(command, 0)
                if channel.poll(min(.1, remaining)):
                    try:
                        result, *details = channel.recv()
                    except EOFError:
                        raise OSError('Provider command helper exited') from None
                    if result == 'finished':
                        return subprocess.CompletedProcess(command, *details)
                    if result == 'timeout':
                        raise subprocess.TimeoutExpired(command, 0)
                    raise OSError('Provider command helper could not run the command')
        finally:
            channel.close()
            process.join(1)
            if process.is_alive():
                process.terminate()
                process.join(1)
            if process.is_alive():
                process.kill()
                process.join()
            process.close()
