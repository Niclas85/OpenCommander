"""Managed, cancellable GIO reads from an existing external FTP mount."""
from contextlib import contextmanager
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time
from urllib.parse import urlsplit

from gi.repository import Gio, GLib

from media_fetch import MediaVersionChanged, fetch, preview_file_stamp


class TargetUnavailable(RuntimeError):
    pass


@contextmanager
def bounded_target(directory, target, size, cancel):
    binary = Path(__file__).with_name('gvfs_ftp_target')
    directory.mkdir(mode=0o700)
    file = target.open('x+b')
    try:
        with file:
            descriptor = file.fileno()
            process = subprocess.Popen([binary, directory, str(size), str(descriptor), str(os.getpid())],
                                       pass_fds=(descriptor,), stdin=subprocess.DEVNULL,
                                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    except OSError as error:
        target.unlink(missing_ok=True)
        raise TargetUnavailable() from error
    try:
        deadline = time.monotonic() + 2.5
        while not directory.is_mount():
            if cancel.is_cancelled():
                raise InterruptedError()
            if process.poll() is not None or time.monotonic() >= deadline:
                raise TargetUnavailable()
            time.sleep(.02)
        yield directory / 'preview'
    finally:
        if directory.is_mount():
            try:
                subprocess.run(['fusermount3', '-uz', directory], stdin=subprocess.DEVNULL,
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=1)
            except (OSError, subprocess.TimeoutExpired):
                pass
        if process.poll() is None:
            process.terminate()
            try:
                process.wait(timeout=.5)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()


def ftp_location(source):
    remote = Gio.File.new_for_path(str(source))
    if urlsplit(remote.get_uri()).scheme not in ('ftp', 'ftps'):
        raise TargetUnavailable()
    return remote


def listed_version(source):
    remote = ftp_location(source)
    # GVFS FTP file-info queries can reuse a cached directory. Enumerating
    # the parent explicitly refreshes the server listing on this backend.
    parent = remote.get_parent()
    if parent is None:
        raise MediaVersionChanged()
    entries = parent.enumerate_children('standard::name,standard::type,standard::size,time::modified',
                                        Gio.FileQueryInfoFlags.NOFOLLOW_SYMLINKS, None)
    try:
        while info := entries.next_file(None):
            if info.get_name() == remote.get_basename():
                if info.get_file_type() != Gio.FileType.REGULAR or not info.has_attribute('standard::size'):
                    raise MediaVersionChanged()
                modified = info.get_attribute_uint64('time::modified') if info.has_attribute('time::modified') else None
                return dict(size=info.get_size(), modified=modified)
    finally:
        entries.close(None)
    raise MediaVersionChanged()


def bounded_copy(source, target, size, expected, cancel):
    if expected is not None and preview_file_stamp(source) != expected:
        raise MediaVersionChanged()
    remote = ftp_location(source)
    with tempfile.TemporaryDirectory(prefix='ftp-stage-', dir=target.parent) as private:
        with bounded_target(Path(private) / 'limit', target, size, cancel) as endpoint:
            loop = GLib.MainLoop()
            failure = []
            def finished(file, result, *_):
                try:
                    file.copy_finish(result)
                except GLib.Error as error:
                    failure.append(error)
                loop.quit()
            def interrupted():
                cancel.cancel()
                return GLib.SOURCE_CONTINUE
            signal_id = GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, signal.SIGTERM, interrupted)
            try:
                remote.copy_async(Gio.File.new_for_path(str(endpoint)), Gio.FileCopyFlags.NONE,
                                  GLib.PRIORITY_DEFAULT, cancel, None, None, finished, None)
                loop.run()
            finally:
                GLib.source_remove(signal_id)
            if failure or cancel.is_cancelled():
                raise InterruptedError()
    if target.stat().st_size != size or expected is not None and preview_file_stamp(source) != expected:
        raise MediaVersionChanged()
    return size


def main():
    request = json.load(sys.stdin)
    source = Path(request['source'])
    if request.get('action') == 'list-version':
        try:
            version = listed_version(source)
        except MediaVersionChanged:
            version = None
        print(json.dumps({'version': version}), flush=True)
        return
    target = Path(request['target'])
    size = request['size']
    expected = request.get('expected')
    if not 0 <= size <= request['limit']:
        raise ValueError('Invalid FTP preview size')

    cancel = Gio.Cancellable.new()
    # Use a Python signal handler so cancellation also works while the FUSE
    # helper starts, before the GIO main loop begins.
    signal.signal(signal.SIGTERM, lambda *_: cancel.cancel())
    try:
        count = bounded_copy(source, target, size, expected, cancel)
    except TargetUnavailable:
        if cancel.is_cancelled():
            raise InterruptedError()
        target.unlink(missing_ok=True)
        count = fetch(source, target, size, lambda _: None, expected=expected)
    print(json.dumps({'done': True, 'bytes': count}), flush=True)


if __name__ == '__main__':
    try:
        main()
    except MediaVersionChanged:
        print(json.dumps({'changed': True}), flush=True)
        sys.exit(1)
    except Exception:
        # Host errors and provider paths must not escape to the GUI's log.
        sys.exit(1)
