#!/usr/bin/env python3
"""Exercise the macOS queue on a disposable, loopback-only rclone NFS export."""
import argparse
from contextlib import contextmanager, nullcontext
import ftplib
import hashlib
import io
import json
import os
from pathlib import Path
import shutil
import signal
import socket
import socketserver
import subprocess
import tempfile
import threading
import time
import unicodedata


REPO = Path(__file__).resolve().parents[1]
RUNTIME = Path.home() / "Library/Application Support/OpenCommander/Runtime"
RCLONE = RUNTIME / "rclone"


def wait_for(condition, message, timeout=12):
    deadline = time.monotonic() + timeout
    while not condition():
        if time.monotonic() >= deadline:
            raise RuntimeError(message)
        time.sleep(0.1)


class AppendRefusingFTP(socketserver.ThreadingTCPServer):
    daemon_threads = True

    class Handler(socketserver.StreamRequestHandler):
        def handle(self):
            with socket.create_connection(self.server.upstream, timeout=5) as upstream:
                upstream.settimeout(None)

                def relay_replies():
                    try:
                        while data := upstream.recv(65536):
                            self.request.sendall(data)
                    except OSError:
                        pass

                threading.Thread(target=relay_replies, daemon=True).start()
                while line := self.rfile.readline(65536):
                    command, _, operand = line.rstrip(b"\r\n").partition(b" ")
                    command = command.upper()
                    if command in {b"APPE", b"STOR"}:
                        self.server.writes.append((command, operand))
                    if command == b"APPE":
                        self.request.sendall(b"502 Append is unsupported by this fixture\r\n")
                    else:
                        upstream.sendall(line)

    def __init__(self, upstream):
        self.upstream = upstream
        self.writes = []
        super().__init__(("127.0.0.1", 0), self.Handler)


@contextmanager
def append_refusing_backend(root):
    backend = root / "Backend"
    backend.mkdir(mode=0o700)
    with socket.socket() as reservation:
        reservation.bind(("127.0.0.1", 0))
        host, port = reservation.getsockname()
    password = "owned-loopback-only"
    with (root / "ftp.log").open("xb") as output:
        server = subprocess.Popen([str(RCLONE), "--config", "/dev/null", "serve", "ftp", str(backend),
            "--addr", f"{host}:{port}", "--user", "fixture", "--pass", password, "--vfs-cache-mode", "off"],
            stdout=output, stderr=output)
    try:
        def accepting_connections():
            if server.poll() is not None:
                raise RuntimeError("Owned FTP server exited before startup")
            try:
                with socket.create_connection((host, port), timeout=1):
                    return True
            except ConnectionRefusedError:
                return False

        wait_for(accepting_connections, "Owned FTP server did not start")
        with AppendRefusingFTP((host, port)) as proxy:
            worker = threading.Thread(target=proxy.serve_forever)
            worker.start()
            try:
                probe = backend / "AppendProbe.txt"
                probe.write_bytes(b"original\n")
                with ftplib.FTP() as client:
                    client.connect(*proxy.server_address, timeout=5)
                    client.login("fixture", password)
                    try:
                        client.storbinary("APPE AppendProbe.txt", io.BytesIO(b"forbidden\n"))
                    except ftplib.error_perm as error:
                        if not str(error).startswith("502 "):
                            raise
                    else:
                        raise AssertionError("Backend accepted append")
                    client.storbinary("STOR WholeWrite.txt", io.BytesIO(b"whole write\n"))
                assert probe.read_bytes() == b"original\n"
                assert (backend / "WholeWrite.txt").read_bytes() == b"whole write\n"
                assert proxy.writes == [(b"APPE", b"AppendProbe.txt"), (b"STOR", b"WholeWrite.txt")]
                proxy.writes.clear()
                print("PASS FTP rejected actual APPE and accepted full STOR", flush=True)
                obscured = subprocess.check_output([str(RCLONE), "obscure", password], text=True).strip()
                yield proxy, ["--ftp-host", host, "--ftp-port", str(proxy.server_address[1]),
                              "--ftp-user", "fixture", "--ftp-pass", obscured]
            finally:
                proxy.shutdown()
                worker.join()
    finally:
        if server.poll() is None:
            server.terminate()
            server.wait(timeout=10)


def verify_append_refused_resume(binary, root, proxy):
    backend, source = root / "Backend", root / "Source"
    completed, partial = backend / "Output/A.txt", backend / "Output/Z.bin"
    originals = {name: (source / name).read_bytes() for name in ("A.txt", "Z.bin")}
    subprocess.run([binary, "pause", root], check=True, timeout=55)
    wait_for(lambda: completed.is_file() and partial.is_file() and partial.stat().st_size == 1024 * 1024,
             "FTP backend did not receive the paused output")
    assert completed.read_bytes() == originals["A.txt"]
    original_prefix = originals["Z.bin"][:1024 * 1024]
    assert partial.read_bytes() == original_prefix
    completed_inode = completed.stat().st_ino
    print("PASS independent FTP backing store has exact completed sibling and 1 MiB partial file", flush=True)

    def replace_prefix_byte(value):
        # An independent writer uses the real mount, then the FTP backing
        # store proves that writeback reached the backend before reopening.
        with (root / "Mount" / "Output" / "Z.bin").open("r+b") as mounted:
            mounted.write(value)
            mounted.flush()
            os.fsync(mounted.fileno())
        expected = value + original_prefix[1:]
        wait_for(lambda: partial.is_file() and partial.read_bytes() == expected,
                 "FTP backend did not receive the independent prefix edit")
        return expected

    changed = replace_prefix_byte(bytes([original_prefix[0] ^ 1]))
    checkpoint = len(proxy.writes)
    subprocess.run([binary, "append-refused-changed-prefix", root], check=True, timeout=55)
    assert partial.read_bytes() == changed
    assert completed.stat().st_ino == completed_inode and completed.read_bytes() == originals["A.txt"]
    assert not any(name.rsplit(b"/", 1)[-1].startswith((b"A.txt", b"Z.bin"))
                   for _, name in proxy.writes[checkpoint:])
    print("PASS actual FTP backing store retains both files without a payload write after refused Resume", flush=True)

    replace_prefix_byte(original_prefix[:1])
    checkpoint = len(proxy.writes)
    subprocess.run([binary, "append-refused-resume", root], check=True, timeout=55)
    wait_for(lambda: partial.is_file() and partial.stat().st_size == len(originals["Z.bin"]),
             "FTP backend did not receive the full resumed file")
    assert completed.stat().st_ino == completed_inode and completed.read_bytes() == originals["A.txt"]
    assert partial.read_bytes() == originals["Z.bin"]
    stores = {name.rsplit(b"/", 1)[-1] for command, name in proxy.writes[checkpoint:] if command == b"STOR"}
    # rclone may upload through a temporary suffix. macOS's ._A.txt is separate metadata.
    for name, expected in ((b"Z.bin", True), (b"A.txt", False)):
        assert any(store == name or store.startswith(name + b".") for store in stores) == expected, stores
    print("PASS cold resume sends full Z.bin via STOR and does not rewrite completed A.txt", flush=True)

    subprocess.run([binary, "append-refused-undo", root], check=True, timeout=55)
    for name, original in originals.items():
        assert (backend / "Output" / name).read_bytes() == original
        assert (source / name).read_bytes() == original
        assert not list(backend.glob(f".OpenCommanderUndo-*/Output/{name}"))
    assert all(command != b"APPE" for command, _ in proxy.writes)
    assert (backend / "AppendProbe.txt").read_bytes() == b"original\n"
    assert (backend / "WholeWrite.txt").read_bytes() == b"whole write\n"
    print("PASS independent FTP readback verifies both versions remain in place and zero APPE from the transfer", flush=True)


def run_fixture(binary, mode):
    prefix = "OpenCommander-CloudLoopbackQA-" if mode.startswith("cloud-") else "OpenCommander-NFS-Publication-"
    root = Path(tempfile.mkdtemp(prefix=prefix, dir="/private/tmp"))
    print("FIXTURE", root, flush=True)
    backend = append_refusing_backend(root) if mode == "append-refused" else nullcontext()
    with backend as ftp:
        run_mounted_fixture(binary, mode, root, ftp)
    shutil.rmtree(root)


def run_mounted_fixture(binary, mode, root, ftp):
    mount, backend, source, cache = (root / name for name in ("Mount", "Backend", "Source", "Cache"))
    for directory in (mount, source, cache):
        directory.mkdir(mode=0o700)
    if ftp is None:
        backend.mkdir(mode=0o700)
    if mode == "cloud-replace-writeback":
        (backend / "Reference.bin").write_bytes(b"Original retained writeback destination\n")
    if mode == "retained-file-cancel":
        (backend / "Output").write_bytes(b"Original NFS replacement fixture\n")
    config = root / "empty.conf"
    config.touch(mode=0o600, exist_ok=False)
    (source / "A.txt").write_bytes(b"completed fixture\n")
    (source / "Z.bin").write_bytes(hashlib.shake_256(b"OpenCommander NFS resume").digest(2 * 1024 * 1024))
    with socket.socket() as reservation:
        reservation.bind(("127.0.0.1", 0))
        port = reservation.getsockname()[1]
    address = f"127.0.0.1:{port}"
    writeback = "8s" if mode in ("writeback", "writeback-detach-at-receipt") else {
        "cloud-writeback": "100s", "cloud-replace-writeback": "40s",
    }.get(mode, "0s")
    def start_server(directory, cache_dir, log):
        remote = ":ftp:" if ftp else str(directory)
        remote_options = ftp[1] if ftp else []
        with log.open("xb") as output:
            server = subprocess.Popen([str(RCLONE), "serve", "nfs", remote, "--addr", address,
                "--config", str(config), "--cache-dir", str(cache_dir), "--vfs-cache-mode", "full",
                "--vfs-write-back", writeback,
                "--file-perms", "0600", "--dir-perms", "0700", "--log-level", "INFO", *remote_options],
                stdout=output, stderr=output)
        deadline = time.monotonic() + 8
        while address not in log.read_text(errors="replace"):
            if server.poll() is not None or time.monotonic() >= deadline:
                stop_server(server)
                raise RuntimeError(f"Owned loopback export did not start. See {log}")
            time.sleep(0.1)
        return server

    def stop_server(server):
        if server.poll() is None:
            server.send_signal(signal.SIGTERM)
            server.wait(timeout=10)

    def snapshot(directory):
        return {str(path.relative_to(directory)): hashlib.sha256(path.read_bytes()).hexdigest() if path.is_file() else None
                for path in directory.rglob("*")}

    server = start_server(backend, cache, root / "rclone.log")
    try:
        options = f"vers=3,tcp,port={port},mountport={port},locallocks,soft,timeo=10,retrans=2"
        mount_command = ["/sbin/mount_nfs", "-o", options, "127.0.0.1:/", str(mount)]
        subprocess.run(mount_command, check=True, timeout=20)
        assert os.path.ismount(mount)
        if ftp:
            verify_append_refused_resume(binary, root, ftp[0])
        elif mode in ("cloud-remount", "cloud-tree-remount"):
            phases = ("resume", "cancel")
            directory = mode == "cloud-tree-remount"
            command = "--nfs-download-tree-remount" if directory else "--nfs-download-remount"
            for action in phases:
                seed = subprocess.run([binary, command, root, action, "seed"], timeout=50)
                assert seed.returncode == -signal.SIGKILL, (action, seed.returncode)
            subprocess.run(["/sbin/umount", mount], check=True, timeout=20)
            assert not os.path.ismount(mount) and not list(mount.iterdir())
            for action in phases:
                subprocess.run([binary, command, root, action, "offline"], check=True, timeout=50)
            assert not list(mount.iterdir())
            subprocess.run(mount_command, check=True, timeout=20)
            assert os.path.ismount(mount)
            expected = bytes([0x63]) * (384 * 1024)
            for action in phases:
                subprocess.run([binary, command, root, action, "remounted"], check=True, timeout=50)
                if directory:
                    published = backend / action / "Prüfordner"
                    assert (published / "Alpha.bin").read_bytes() == expected
                    assert (published / "Zweite Grüße.txt").read_bytes() == "Zweite geprüfte Cloud-Datei.\n".encode()
                    assert not list((published / "Leer").iterdir())
                    names = {"Alpha.bin", "Zweite Grüße.txt", "Leer"}
                    visible = []
                    for entry in published.iterdir():
                        name = unicodedata.normalize("NFC", entry.name)
                        if name.startswith("._"):
                            # The macOS NFS client can store metadata separately.
                            assert name[2:] in names
                            with entry.open("rb") as metadata:
                                assert metadata.read(4) == bytes.fromhex("00051607")
                        else:
                            visible.append(name)
                    assert len(visible) == len(names) and set(visible) == names
                else:
                    assert (backend / action / "Reference.bin").read_bytes() == expected
            print("PASS independent NFS backend confirms both retained downloads after remount", flush=True)
        elif mode in ("cloud-writeback", "cloud-replace-writeback"):
            replace = mode == "cloud-replace-writeback"
            command = "--nfs-download-replace" if replace else "--nfs-download-only"
            subprocess.run([binary, command, root], check=True, timeout=55)
            exported = backend / "Reference.bin"
            expected = bytes([0x24]) * (256 * 1024)
            wait_for(lambda: exported.is_file() and exported.read_bytes() == expected,
                     "Backend did not receive the byte-exact cloud download after writeback", timeout=120)
            if replace:
                previous = b"Original retained writeback destination\n"

                def previous_version_is_preserved():
                    paths = list(backend.glob(".OpenCommanderUndo-*/previous"))
                    return len(paths) == 1 and paths[0].read_bytes() == previous

                wait_for(previous_version_is_preserved, "The previous NFS version was not retained independently", timeout=65)
                print("PASS independent backend has the new bytes and the exact previous version", flush=True)
            elif not {entry.name for entry in backend.iterdir()} <= {exported.name, "._" + exported.name}:
                raise RuntimeError("Cloud download produced unrelated files on the external backend")
            if any(".OpenCommanderExclusive-" in entry.name for entry in backend.rglob("*")):
                raise RuntimeError("Cloud download wrote its publication journal into the external backend")
            print("PASS independent loopback backend exact after delayed synchronization", flush=True)
        elif mode == "retained-file-cancel":
            subprocess.run([binary, mode, root], check=True, timeout=55)
            expected = b"Original NFS replacement fixture\n"
            restored = backend / "Output"
            wait_for(lambda: restored.is_file() and restored.read_bytes() == expected,
                     "The backend did not receive the original file after cancellation")
            print("PASS independent NFS backend sees the restored original after cancellation", flush=True)
        elif mode == "portable-millisecond-dates":
            subprocess.run([binary, mode, root], check=True, timeout=55)
        elif mode in ("writeback", "writeback-detach-at-receipt"):
            subprocess.run([binary, mode, root], check=True, timeout=55)
            expected = (root / "Writeback.bin").read_bytes()
            exported = backend / "Writeback.bin"
            deadline = time.monotonic() + 20
            while not exported.is_file() or exported.read_bytes() != expected:
                if time.monotonic() >= deadline:
                    raise RuntimeError("Backend did not receive the owned writeback file")
                time.sleep(0.1)
            remote_names = {entry.name for entry in backend.iterdir()}
            if not remote_names <= {exported.name, "._" + exported.name}:
                raise RuntimeError("The backend received files other than the payload and its macOS metadata")
            print("PASS transfer journal stays off the external writeback backend", flush=True)
            print("PASS independent backend SHA-256", hashlib.sha256(exported.read_bytes()).hexdigest(), flush=True)
            if mode == "writeback":
                subprocess.run([binary, "writeback-reopen", root], check=True, timeout=55)
                subprocess.run(["/sbin/umount", mount], check=True, timeout=20)
            assert not os.path.ismount(mount)
            local_control = mount / exported.name
            with local_control.open("xb") as stream:
                stream.write(expected)
            remote_metadata = exported.stat()
            os.utime(local_control, ns=(remote_metadata.st_atime_ns, remote_metadata.st_mtime_ns))
            queue_store = root / "Queue" / "copy-jobs-v1.json"
            saved = json.loads(queue_store.read_bytes())["jobs"]
            subprocess.run([binary, "offline-writeback-reopen", root], check=True, timeout=55)
            reopened = json.loads(queue_store.read_bytes())["jobs"]
            assert len(saved) == len(reopened) == 1 and saved[0]["id"] == reopened[0]["id"]
            assert reopened[0]["externalSynchronizationUnverified"] is True
            assert local_control.read_bytes() == expected and exported.read_bytes() == expected
        else:
            phases = {"replace-resume": "pause-replace", "replace-cancel": "pause-replace",
                      "move": "pause-move", "replace-move": "pause-replace-move",
                      "outbound-move": "pause-outbound-move", "outbound-replace-move": "pause-outbound-replace-move",
                      "outbound-replace-copy": "pause-outbound-replace-copy",
                      "outbound-single-file-move": "pause-outbound-single-file-move",
                      "outbound-retention-resume": "pause-outbound-retention",
                      "outbound-retention-tampered": "pause-outbound-retention",
                      "outbound-remounted-move": "pause-outbound-move",
                      "outbound-foreign-export-move": "pause-outbound-move",
                      "outbound-remounted-retention-resume": "pause-outbound-retention",
                      "remounted-after-offline-replace-cancel": "pause-replace",
                      "remounted-after-offline-blocked-replace-cancel": "pause-replace",
                      "backup-resume": "pause-backup", "backup-tampered": "pause-backup"}
            pause = phases.get(mode, "pause")
            subprocess.run([binary, pause, root], check=True, timeout=55)
            foreign = "foreign-export" in mode
            if "remounted" in mode or foreign:
                subprocess.run(["/sbin/umount", mount], check=True, timeout=20)
                if mode == "remounted-after-offline":
                    subprocess.run([binary, "offline-probe", root], check=True, timeout=55)
                if mode.startswith("remounted-after-offline-") and mode.endswith("-cancel"):
                    subprocess.run([binary, "offline-cancel-probe", root], check=True, timeout=55)
                if foreign:
                    stop_server(server)
                    clone = root / "ForeignBackend"
                    shutil.copytree(backend, clone)
                    original = snapshot(clone)
                    local_target = snapshot(root / "Output")
                    server = start_server(clone, root / "ForeignCache", root / "foreign-rclone.log")
                subprocess.run(mount_command, check=True, timeout=20)
                assert os.path.ismount(mount)
            subprocess.run([binary, mode, root], check=True, timeout=55)
            if foreign:
                assert snapshot(clone) == original
                assert snapshot(root / "Output") == local_target
                print("PASS cloned foreign export remains byte-identical at the same loopback endpoint", flush=True)
    finally:
        try:
            if os.path.ismount(mount):
                subprocess.run(["/sbin/umount", mount], check=True, timeout=20)
        finally:
            stop_server(server)
        assert not os.path.ismount(mount)
        print("DETACHED", mount, flush=True)


def main():
    modes = ("remounted-after-offline", "remounted-after-offline-cancel", "remounted-after-offline-replace-cancel",
             "remounted-after-offline-blocked-replace-cancel",
             "remounted", "remounted-cancel", "foreign-export", "outbound-foreign-export-move",
             "outbound-remounted-move", "outbound-remounted-retention-resume",
             "outbound-move", "outbound-replace-move", "outbound-replace-copy", "outbound-single-file-move",
             "outbound-retention-resume", "outbound-retention-tampered", "resume", "append-refused", "cancel",
             "replace-resume", "replace-cancel", "retained-file-cancel", "portable-millisecond-dates",
             "move", "replace-move", "backup-resume", "backup-tampered", "writeback", "writeback-detach-at-receipt")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", nargs="*", metavar="MODE", help="Only run the named cases. Default: all.")
    selected = parser.parse_args().mode or modes
    available = modes + ("cloud-writeback", "cloud-replace-writeback", "cloud-remount", "cloud-tree-remount")
    invalid = set(selected) - set(available)
    if invalid:
        parser.error(f"unknown case(s): {', '.join(sorted(invalid))}. Available: {', '.join(available)}")
    checksum_file = RUNTIME / "binary-sha256.txt"
    if not RCLONE.is_file() or not checksum_file.is_file():
        raise SystemExit("The installed OpenCommander rclone runtime is required.")
    if hashlib.sha256(RCLONE.read_bytes()).hexdigest() != checksum_file.read_text().strip():
        raise SystemExit("The installed rclone runtime does not match its recorded checksum.")
    cloud_modes = [mode for mode in selected if mode.startswith("cloud-")]
    if cloud_modes:
        output = subprocess.check_output(["/bin/sh", REPO / "tests/run-cloud-checkpoint-tests.sh", "--build-only"],
                                         text=True)
        builds = [line.removeprefix("CLOUD_CHECKPOINT_BUILD ") for line in output.splitlines()
                  if line.startswith("CLOUD_CHECKPOINT_BUILD ")]
        [build] = map(Path, builds)
        assert build.parent == Path("/private/tmp") and build.name.startswith("OpenCommander-CloudCheckpointBuild-")
        print("CLOUD_CHECKPOINT_BUILD", build, flush=True)
        for mode in cloud_modes:
            run_fixture(build / "cloud-checkpoint-tests", mode)
        selected = [mode for mode in selected if mode not in cloud_modes]
    if not selected:
        return
    with tempfile.TemporaryDirectory(prefix="OpenCommander-NFSBuild-", dir="/private/tmp") as build:
        binary = Path(build) / "nfs-resume-tests"
        files = ["CommanderProfile", "Localization", "FileOperationSafety", "CommanderPrivateStore",
                 "CommanderHistoryStore", "DurableFileCopy", "VolumeIdentity",
                 "DurableTreeTransfer", "NASExclusiveCopy", "DurableTransferQueue"]
        subprocess.run(["swiftc", "-j", "1", "-D", "OPENCOMMANDER_NAS", "-parse-as-library",
            *[REPO / "ios/OpenCommander" / (name + ".swift") for name in files],
            REPO / "ios/tests/NFSResumeTests/main.swift", "-o", binary], check=True)
        for mode in selected:
            run_fixture(binary, mode)


if __name__ == "__main__":
    main()
