#!/bin/sh
set -eu
task_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
task_output=$(mktemp -d)
trap 'rm -rf "$task_output"' EXIT HUP INT TERM
swiftc "$task_root/ios/OpenCommander/CommanderProfile.swift" "$task_root/ios/OpenCommander/Localization.swift" \
    "$task_root/ios/OpenCommander/FileOperationSafety.swift" "$task_root/ios/OpenCommander/MacFileSystem.swift" \
    "$task_root/ios/OpenCommander/VolumeIdentity.swift" \
    "$task_root/ios/OpenCommander/RemoteConnection.swift" "$task_root/ios/OpenCommander/CloudConnection.swift" \
    "$task_root/ios/OpenCommander/OneDriveClient.swift" "$task_root/ios/OpenCommander/PublicCloudOAuth.swift" \
    "$task_root/ios/OpenCommander/SharedDirectoryReads.swift" \
    "$task_root/ios/tests/CloudStorageTests/main.swift" -o "$task_output/cloud-storage-tests"
if test "${1-}" = --rclone-mount-pair || test "${1-}" = --rclone-mount-providers; then
    test "$#" = 1
    python3 - "$task_output/cloud-storage-tests" "$1" <<'PY'
from contextlib import ExitStack
import hashlib
import os
from pathlib import Path
import shutil
import socket
import subprocess
import sys
import tempfile
import time

runtime = Path.home() / "Library/Application Support/OpenCommander/Runtime"
binary = runtime / "rclone"
assert hashlib.sha256(binary.read_bytes()).hexdigest() == (runtime / "binary-sha256.txt").read_text().strip()
root = Path(tempfile.mkdtemp(prefix="OpenCommander-RclonePair-", dir="/private/tmp"))
print("FIXTURE", root, flush=True)
servers = []
providers = [("First", "drive"), ("Second", "dropbox")]
if sys.argv[2] == "--rclone-mount-providers":
    providers += [("Third", "onedrive"), ("Fourth", "iclouddrive")]

def detach(server, mount, config, original):
    try:
        config.write_text(original)
        if os.path.ismount(mount):
            subprocess.run(["/sbin/umount", mount], check=True, timeout=20)
    finally:
        if server.poll() is None:
            server.terminate()
            try:
                server.wait(timeout=10)
            except subprocess.TimeoutExpired:
                server.kill()
                server.wait(timeout=10)

try:
    with ExitStack() as cleanup:
        for name, provider in providers:
            mount = root / name
            backend = root / (name + "Backend")
            mount.mkdir()
            backend.mkdir()
            (backend / "proof.txt").write_text(name)
            remote_config = backend / "rclone.conf"
            remote_config.touch(mode=0o600, exist_ok=False)
            remote_config.write_text(f"[fixture]\ntype = {provider}\n")
            program = binary
            config = root / (name + ".conf")
            config_args = ["--config", config]
            if name == "Fourth":
                portable = root / "Portable"
                portable.mkdir(mode=0o700)
                program = portable / "rclone"
                # A same-volume APFS clone keeps the portable-binary test
                # usable without a second full allocation of the runtime.
                subprocess.run(["/bin/cp", "-cp", binary, program], check=True)
                config = portable / "rclone.conf"
                config_args = []
            original = f"[fixture]\ntype = alias\nremote = {backend}\n"
            config.touch(mode=0o600, exist_ok=False)
            config.write_text(original)
            mount_arg = Path("/tmp") / root.name / name if name == "First" else mount
            options = ["--vfs-cache-mode", "full", "--vfs-write-back", "8s", "--vfs-cache-max-age", "5m",
                       "--vfs-cache-max-size=16M", "--vfs-cache-min-free-space", "1M",
                       "--vfs-cache-poll-interval", "1m"] if name == "Second" else []
            early = []
            if name == "Second":
                options += ["--log-file", root / "rclone-drive.log", "--log-format=pid,time",
                            "--dir-cache-time", "5m", "--poll-interval=30s", "--bwlimit=128k"]
            if name == "Third":
                early = [*config_args, "--log-level", "ERROR", "--log-file", root / "rclone-onedrive.log"]
                config_args = []
            if name == "Fourth":
                options += ["--bwlimit", "128k"]
            explicit_nfs = name == "First" and sys.argv[2] == "--rclone-mount-providers"
            if explicit_nfs:
                with socket.socket() as reservation:
                    reservation.bind(("127.0.0.1", 0))
                    port = reservation.getsockname()[1]
                address = f"127.0.0.1:{port}"
                command = ["serve", "nfs", "fixture:"]
                options += ["--file-perms", "0600", "--dir-perms", "0700", "--ask-password=false"]
            else:
                address = "127.0.0.1:0"
                command = ["nfsmount", "fixture:", mount_arg]
            report = root / (name + ".log")
            with report.open("xb") as log:
                server = subprocess.Popen(
                    [program, *early, *command, *config_args, "--cache-dir", root / (name + "Cache"),
                     "--read-only", "--addr", address, *options],
                    stdout=log, stderr=log, env={key: value for key, value in os.environ.items() if not key.startswith("RCLONE_")})
            cleanup.callback(detach, server, mount, config, original)
            servers.append(mount)
            deadline = time.monotonic() + 12
            if explicit_nfs:
                while address not in report.read_text():
                    if server.poll() is not None or time.monotonic() >= deadline:
                        raise RuntimeError("local rclone NFS export did not start")
                    time.sleep(0.1)
                subprocess.run(["/sbin/mount_nfs", "-o", f"vers=3,tcp,port={port},mountport={port},locallocks,soft",
                                "127.0.0.1:/", mount_arg], check=True, timeout=15)
            while not os.path.ismount(mount):
                if server.poll() is not None or time.monotonic() >= deadline:
                    raise RuntimeError((root / (name + ".log")).read_text())
                time.sleep(0.1)
            assert (mount / "proof.txt").read_text() == name
            # rclone already opened an owned local alias. Change only the
            # metadata that OpenCommander reads, without any cloud connection.
            config.write_text(f"[fixture]\ntype = {provider}\n")
        subprocess.run([sys.argv[1], sys.argv[2], root], check=True, timeout=75)
finally:
    assert not any(os.path.ismount(mount) for mount in servers)
    print("DETACHED", root, flush=True)
shutil.rmtree(root)
PY
    exit
fi
"$task_output/cloud-storage-tests" "$@"
