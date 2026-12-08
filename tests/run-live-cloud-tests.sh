#!/bin/sh
# Explicit live test only. Default is readonly; no account login or public link.
set -eu
run_live_acceptance() {
task_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
task_mode=${1:---check-only}
case "$task_mode" in --check-only|--confirm-existing-drive-binding|--prepare-owned-dropbox-delete|--run-owned-fixtures|--run-owned-replacement-roundtrip|--run-owned-cross-drive-dropbox|--run-owned-cross-dropbox-drive|--run-owned-cross-kill-drive-dropbox|--run-owned-cross-kill-dropbox-drive|--run-owned-cross-queued-replace-drive-dropbox|--run-owned-cross-queued-replace-dropbox-drive|--run-owned-upload-cancel-dropbox|--run-owned-upload-cancel-drive|--run-owned-replacement-cancel-dropbox|--run-owned-replacement-cancel-drive|--verify-owned-parallel-list|--run-owned-google-delete-undo) ;; *) echo 'Unsupported live test mode' >&2; exit 2 ;; esac
task_fixture=$(mktemp -d /private/tmp/OpenCommander-LiveCloudQA-XXXXXX)
echo "LOCAL_OWNED_FIXTURE $task_fixture"
if test "$task_mode" = --verify-owned-parallel-list; then
    task_previous=${2:?Specify a previous OpenCommander live-test fixture}
    test "$(dirname "$task_previous")" = /private/tmp
    case "$(basename "$task_previous")" in OpenCommander-LiveCloudQA-??????) ;; *) exit 2 ;; esac
    test ! -L "$task_previous"
    test -f "$task_previous/OwnedProfiles.json" && test ! -L "$task_previous/OwnedProfiles.json"
    install -m 600 "$task_previous/OwnedProfiles.json" "$task_fixture/OwnedProfiles.json"
fi
shasum -a 256 "$task_root/ios/tests/LiveCloudTests/main.swift" \
    "$task_root/ios/OpenCommander/CloudFileClient.swift" "$task_root/ios/OpenCommander/OnlineUndo.swift" "$task_root/ios/OpenCommander/OnlineUndo/"*.swift \
    "$task_root/ios/OpenCommanderMacBridge/CloudConfigurationLease.swift" \
    "$task_root/ios/OpenCommanderMacBridge/RcloneRuntime.swift"
swiftc "$task_root/ios/OpenCommander/CommanderProfile.swift" -j 1 -disable-batch-mode -D OPENCOMMANDER_NAS -parse-as-library \
    "$task_root/ios/OpenCommander/CloudConnection.swift" \
    "$task_root/ios/OpenCommander/Localization.swift" \
    "$task_root/ios/OpenCommander/FileOperationSafety.swift" \
    "$task_root/ios/OpenCommander/SharedDirectoryReads.swift" \
    "$task_root/ios/OpenCommander/OneDriveClient.swift" \
    "$task_root/ios/OpenCommander/RemoteConnection.swift" \
    "$task_root/ios/OpenCommander/RemoteFileClient.swift" \
    "$task_root/ios/OpenCommander/CloudFileClient.swift" \
    "$task_root/ios/OpenCommander/OnlineUndo.swift" "$task_root/ios/OpenCommander/OnlineUndo/"*.swift \
    "$task_root/ios/OpenCommander/CommanderPrivateStore.swift" \
    "$task_root/ios/OpenCommander/CloudTransferQueue.swift" \
    "$task_root/ios/OpenCommander/CloudTransferCheckpoints.swift" \
    "$task_root/ios/OpenCommander/CloudDownloadPublication.swift" \
    "$task_root/ios/OpenCommander/CommanderHistoryStore.swift" \
    "$task_root/ios/OpenCommander/DurableTransferQueue.swift" \
    "$task_root/ios/OpenCommander/DurableFileCopy.swift" \
    "$task_root/ios/OpenCommander/VolumeIdentity.swift" \
    "$task_root/ios/OpenCommander/DurableTreeTransfer.swift" \
    "$task_root/ios/OpenCommander/NASExclusiveCopy.swift" \
    "$task_root/ios/OpenCommanderMacBridge/RcloneRuntime.swift" \
    "$task_root/ios/OpenCommanderMacBridge/CloudConfigurationLease.swift" \
    "$task_root/ios/tests/LiveCloudTests/main.swift" -o "$task_fixture/live-cloud-tests"
if test "$task_mode" = --verify-owned-parallel-list; then
    # Token refresh may rewrite its config. Confine it to private copies
    # that exist only for this read-only fixture run.
    task_clear_parallel_credentials() {
        rm -f -- "$task_fixture/drive.conf" "$task_fixture/dropbox.conf"
    }
    trap task_clear_parallel_credentials EXIT
    python3 - "$task_fixture" <<'PY'
import json
import os
from pathlib import Path
import stat
import sys

root = Path(sys.argv[1])
profile_file = root / "OwnedProfiles.json"
profiles = json.loads(profile_file.read_bytes())
if not isinstance(profiles, dict) or not profiles.keys() or not profiles.keys() <= {"drive", "dropbox"}:
    raise SystemExit("Expected at least one owned Google Drive or Dropbox test profile")
for kind, profile in profiles.items():
    assert profile["kind"] == kind
    original = Path(profile["configPath"])
    with os.fdopen(os.open(original, os.O_RDONLY | os.O_NOFOLLOW), "rb") as source:
        info = os.fstat(source.fileno())
        assert stat.S_ISREG(info.st_mode) and info.st_uid == os.getuid()
        assert info.st_nlink == 1 and info.st_mode & 0o077 == 0
        data = source.read(1024 * 1024 + 1)
    assert 0 < len(data) <= 1024 * 1024
    copy = root / (kind + ".conf")
    with os.fdopen(os.open(copy, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "wb") as target:
        target.write(data)
    profile["configPath"] = str(copy)
profile_file.write_text(json.dumps(profiles))
PY
    "$task_fixture/live-cloud-tests" "$task_mode" "$task_fixture" --state-dir "$task_fixture/State"
else
    "$task_fixture/live-cloud-tests" "$task_mode" "$task_fixture"
fi
case "$task_mode" in
--run-owned-cross-queued-replace-*)
    task_crash_status=0
    "$task_fixture/live-cloud-tests" --crash-owned-cross-queued-replace "$task_fixture" || task_crash_status=$?
    test "$task_crash_status" -eq 137
    test -f "$task_fixture/CrossQueuePublication.txt"
    echo 'PASS expected own-process SIGKILL with live replacement published and source still present'
    "$task_fixture/live-cloud-tests" --resume-owned-cross-queued-replace "$task_fixture"
    "$task_fixture/live-cloud-tests" --undo-owned-cross-queued-replace "$task_fixture"
;; --run-owned-cross-*)
    # Each phase is a separate process; no in-memory client/journal survives.
    case "$task_mode" in --run-owned-cross-kill-*)
        task_crash_status=0
        "$task_fixture/live-cloud-tests" --crash-owned-cross "$task_fixture" || task_crash_status=$?
        test "$task_crash_status" -eq 137
        test -f "$task_fixture/PublicationCommitted.txt"
        echo 'PASS expected own-process SIGKILL after real server publication'
        "$task_fixture/live-cloud-tests" --verify-owned-cross-publication "$task_fixture"
    ;; esac
    "$task_fixture/live-cloud-tests" --resume-owned-cross "$task_fixture"
    "$task_fixture/live-cloud-tests" --undo-owned-cross "$task_fixture"
;; --run-owned-replacement-roundtrip)
    "$task_fixture/live-cloud-tests" --undo-owned-replacements "$task_fixture"
;; --run-owned-google-delete-undo)
    "$task_fixture/live-cloud-tests" --undo-owned-google-deletion "$task_fixture"
esac
}
# Parse the complete driver before launching long-lived phases. An editor
# updating this source must not alter the tail of an already-running shell.
run_live_acceptance "$@"
