#!/bin/sh
# Isolated image only. No sudo, personal disk or security-setting changes.
set -eu
case "${1-}:$#" in :0|--trash:1|--wrong-volume:1|--read-only-original:1|--exfat-peer:1|--active-disconnect:1|--detach-before-selection:1|--selected-source:1|--selected-source-file:1|--fskit-publication:1|--fskit-resume:1|--legacy-publication:1|--legacy-file-retry:1|--legacy-tree-retry:1|--legacy-tree-move:1|--legacy-tree-replace:1|--legacy-tree-move-replace:1|--legacy-displaced-cancel:1|--legacy-displaced-resume:1) ;; *) echo "Usage: $0 [--trash|--wrong-volume|--read-only-original|--exfat-peer|--active-disconnect|--detach-before-selection|--selected-source|--selected-source-file|--fskit-publication|--fskit-resume|--legacy-publication|--legacy-file-retry|--legacy-tree-retry|--legacy-tree-move|--legacy-tree-replace|--legacy-tree-move-replace|--legacy-displaced-cancel|--legacy-displaced-resume]" >&2; exit 1;; esac
task_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
task_app=${OPENCOMMANDER_NTFS_TEST_APP:-/Applications/OpenCommander.app}
case "$task_app" in /*/OpenCommander.app) ;; *) exit 2 ;; esac
task_extension="$task_app/Contents/Extensions/OpenCommanderNTFSModule.appex"
xcrun swift "$task_root/ntfs/NTFS3G/tests/signature_preflight.swift" "$task_extension"
task_type=$(plutil -extract EXAppExtensionAttributes.FSShortName raw -o - "$task_extension/Contents/Info.plist")
case "$task_type" in openntfs|openntfs2) ;; *) echo "Unexpected installed filesystem type" >&2; exit 1;; esac
task_output=$(mktemp -d /private/tmp/OpenCommander-NTFS-Queue-XXXXXX)
task_device=
task_peer=
task_status=0
task_cleanup() {
    task_status=$?
    if test -n "$task_peer"; then hdiutil detach "$task_peer" || task_status=1; fi
    if test -n "$task_device"; then hdiutil detach "$task_device" || exit 1; fi
    echo "Retained isolated fixture: $task_output"
    exit "$task_status"
}
trap task_cleanup EXIT
mkdir "$task_output/mount"
mount_fixture() {
    task_image=$1
    task_options=nosuid,nodev,noowners
    if test "${2-}" = --read-only; then
        set -- -readonly
        task_options=ro,$task_options
    else
        set --
    fi
    task_device=$(hdiutil attach "$@" -nomount -imagekey diskimage-class=CRawDiskImage -plist "$task_image" | plutil -extract system-entities.0.dev-entry raw -o - -)
    case "$task_device" in /dev/disk[0-9]*) ;; *) echo "Unexpected fixture device" >&2; exit 1;; esac
    test "$(diskutil info -plist "$task_device" | plutil -extract VirtualOrPhysical raw -o - -)" = Virtual
    test "$(diskutil info -plist "$task_device" | plutil -extract BusProtocol raw -o - -)" = "Disk Image"
    test "$(diskutil info -plist "$task_device" | plutil -extract TotalSize raw -o - -)" = 67108864
    xcrun swift "$task_root/ntfs/NTFS3G/tests/run_bounded.swift" 45 /sbin/mount -F -t "$task_type" -o "$task_options" "$task_device" "$task_output/mount"
    python3 - "$task_extension" <<'PY'
from pathlib import Path
import hashlib
import os
import plistlib
import subprocess
import sys

extension = Path(sys.argv[1])
expected = extension / "Contents/MacOS/OpenCommanderNTFSModule"
processes = subprocess.check_output(["/bin/ps", "-axww", "-o", "pid=,comm="], text=True)
drivers = []
for row in processes.splitlines():
    columns = row.strip().split(maxsplit=1)
    if len(columns) == 2 and columns[1].endswith("/Contents/MacOS/OpenCommanderNTFSModule"):
        drivers.append((int(columns[0]), columns[1]))
if not drivers or not all(os.path.samefile(path, expected) for _, path in drivers):
    sys.exit(f"REFUSED: expected only the running driver from the chosen app; observed {drivers}")
# After an atomic app update ps can still show the old launch path.
# Verify the actual mapped binary, including its inode, before claiming a pass.
for pid, _ in drivers:
    mapped = subprocess.check_output(["/usr/sbin/lsof", "-a", "-p", str(pid), "-d", "txt", "-Fin"], text=True)
    inode = None
    for field in mapped.splitlines():
        if field.startswith("i"):
            inode = field[1:]
        elif field == "n" + str(expected) and inode == str(expected.stat().st_ino):
            break
    else:
        sys.exit(f"REFUSED: driver process {pid} does not have the installed binary mapped")
with (extension / "Contents/Info.plist").open("rb") as handle:
    version = plistlib.load(handle)["CFBundleVersion"]
digest = hashlib.sha256(expected.read_bytes()).hexdigest()
pids = ",".join(str(pid) for pid, _ in drivers)
print(f"PASS exact running NTFS driver build={version} pids={pids} sha256={digest}")
PY
}
entry=ExternalFilesystemTests
if test "${1-}" = --trash; then entry=DesktopTrashTests; fi
swiftc "$task_root/ios/OpenCommander/DesktopTrash.swift" "$task_root/ios/OpenCommander/CommanderProfile.swift" -D OPENCOMMANDER_NAS "$task_root/ios/OpenCommander/Localization.swift" \
    "$task_root/ios/OpenCommander/CommanderTools.swift" \
    "$task_root/ios/OpenCommander/FileOperationSafety.swift" \
    "$task_root/ios/OpenCommander/DurableFileCopy.swift" \
    "$task_root/ios/OpenCommander/VolumeIdentity.swift" \
    "$task_root/ios/OpenCommander/DurableTreeTransfer.swift" \
    "$task_root/ios/OpenCommander/DurableTransferQueue.swift" \
    "$task_root/ios/OpenCommander/NASExclusiveCopy.swift" \
    "$task_root/ios/tests/$entry/main.swift" -o "$task_output/transfer-tests"
task_mkntfs="$task_root/ntfs/NTFS3G/.build-native/ntfs-3g-2026.7.7/ntfsprogs/mkntfs"
if test "${1-}" = --trash || test "${1-}" = --fskit-resume || test "${1-}" = --fskit-publication || test "${1-}" = --read-only-original || test "${1-}" = --active-disconnect || test "${1-}" = --detach-before-selection; then
    # The targeted queue regressions only need a freshly formatted image.
    mkfile -n 64m "$task_output/test.ntfs"
    "$task_mkntfs" -F -Q -L OCQUEUE "$task_output/test.ntfs"
else
    "$task_root/ntfs/NTFS3G/.build-native/image-tests" "$task_output/test.ntfs" "$task_mkntfs" --clean
fi
mount_exfat_peer() {
    hdiutil attach -nomount -imagekey diskimage-class=CRawDiskImage -plist "$task_output/peer.raw" > "$task_output/peer.plist"
    candidate=$(plutil -extract system-entities.0.dev-entry raw -o - "$task_output/peer.plist")
    printf '%s\n' "$candidate" | grep -Eq '^/dev/disk[0-9]+$'
    hdiutil info -plist > "$task_output/images.plist"
    python3 - "$task_output" "$candidate" <<'PY'
from pathlib import Path
import plistlib
import sys

root, device = Path(sys.argv[1]), sys.argv[2]
images = plistlib.loads((root / "images.plist").read_bytes())["images"]
assert any(Path(image["image-path"]).resolve() == root / "peer.raw"
           and [entity["dev-entry"] for entity in image["system-entities"]] == [device]
           for image in images)
PY
    task_peer=$candidate
    diskutil info -plist "$task_peer" > "$task_output/peer-info.plist"
    test "$(plutil -extract VirtualOrPhysical raw -o - "$task_output/peer-info.plist")" = Virtual
    test "$(plutil -extract BusProtocol raw -o - "$task_output/peer-info.plist")" = "Disk Image"
    test "$(plutil -extract TotalSize raw -o - "$task_output/peer-info.plist")" = 67108864
    if test "$1" = format; then /sbin/newfs_exfat -v OCEXFATPEER "$task_peer"; fi
    # Disk Arbitration selects the system exFAT implementation, including FSKit.
    diskutil mount -mountOptions nosuid,nodev,noowners -mountPoint "$task_output/peer" "$task_peer"
}
mount_fixture "$task_output/test.ntfs"
if test "${1-}" = --trash; then
    "$task_output/transfer-tests" "$task_output" --trash
    exit 0
fi
if test "${1-}" = --fskit-publication; then
    "$task_output/transfer-tests" "$task_output/mount" --fskit-queued-case-alias
    "$task_output/transfer-tests" "$task_output/mount" --fskit-publication
    "$task_output/transfer-tests" "$task_output/mount" --fskit-chained-undo
    exit
fi
if test "${1-}" = --legacy-publication; then
    "$task_output/transfer-tests" "$task_output/mount" --legacy-publication
    exit
fi
if test "${1-}" = --legacy-displaced-cancel || test "${1-}" = --legacy-displaced-resume; then
    OC_TEST_LEGACY_DISPLACED_RESUME=0
    if test "$1" = --legacy-displaced-resume; then OC_TEST_LEGACY_DISPLACED_RESUME=1; fi
    export OC_TEST_LEGACY_DISPLACED_RESUME
    "$task_output/transfer-tests" "$task_output/mount" --legacy-displaced-cancel
    exit
fi
case "${1-}" in
--legacy-file-retry|--legacy-tree-retry|--legacy-tree-move|--legacy-tree-replace|--legacy-tree-move-replace)
    OC_TEST_NTFS_LEGACY_TREE=0
    OC_TEST_NTFS_LEGACY_MOVE=0
    OC_TEST_NTFS_LEGACY_REPLACE=0
    if test "$1" != --legacy-file-retry; then OC_TEST_NTFS_LEGACY_TREE=1; fi
    case "$1" in *-move|*-move-replace) OC_TEST_NTFS_LEGACY_MOVE=1 ;; esac
    case "$1" in *-replace) OC_TEST_NTFS_LEGACY_REPLACE=1 ;; esac
    export OC_TEST_NTFS_LEGACY_TREE OC_TEST_NTFS_LEGACY_MOVE OC_TEST_NTFS_LEGACY_REPLACE
    "$task_output/transfer-tests" "$task_output/mount" --legacy-file-record
    hdiutil detach "$task_device"
    task_device=
    "$task_output/transfer-tests" "$task_output/mount" --legacy-file-offline
    mount_fixture "$task_output/test.ntfs"
    "$task_output/transfer-tests" "$task_output/mount" --legacy-file-retry
    exit
    ;;
esac
if test "${1-}" = --fskit-resume || test "${1-}" = --read-only-original; then
    "$task_output/transfer-tests" "$task_output/mount" --fskit-pause
    hdiutil detach "$task_device"
    task_device=
    "$task_output/transfer-tests" "$task_output/mount" --fskit-offline
    if test "${1-}" = --read-only-original; then
        task_before=$(shasum -a 256 "$task_output/test.ntfs" | cut -d ' ' -f 1)
        mount_fixture "$task_output/test.ntfs" --read-only
        "$task_output/transfer-tests" "$task_output/mount" --fskit-read-only
        hdiutil detach "$task_device"
        task_device=
        test "$task_before" = "$(shasum -a 256 "$task_output/test.ntfs" | cut -d ' ' -f 1)"
        echo "PASS read-only reconnect left the underlying NTFS image SHA-256 unchanged"
        mount_fixture "$task_output/test.ntfs"
        "$task_output/transfer-tests" "$task_output/mount" --fskit-remounted
        exit
    fi
    task_other="$task_output/different.ntfs"
    mkfile -n 64m "$task_other"
    "$task_mkntfs" -F -Q -L OCDIFFERENT "$task_other"
    mount_fixture "$task_other"
    # Check user data independently of FSKit's filesystem housekeeping.
    task_control="$task_output/mount/Unrelated target.txt"
    (set -C; printf '%s\n' 'Unrelated content on the replacement volume' > "$task_control")
    task_before=$(shasum -a 256 "$task_control")
    "$task_output/transfer-tests" "$task_output/mount" --fskit-wrong-volume
    test "$(shasum -a 256 "$task_control")" = "$task_before"
    test ! -e "$task_output/mount/Fortsetzen 日本語.bin"
    echo 'PASS replacement volume keeps its unrelated file and receives no transfer output'
    hdiutil detach "$task_device"
    task_device=
    mount_fixture "$task_output/test.ntfs"
    "$task_output/transfer-tests" "$task_output/mount" --fskit-remounted
    exit
fi
if test "${1-}" = --selected-source || test "${1-}" = --selected-source-file; then
    OC_TEST_NTFS_SELECTION_MODE="$1" "$task_output/transfer-tests" "$task_output/mount" --selected-source-record
    hdiutil detach "$task_device"
    task_device=
    "$task_output/transfer-tests" "$task_output/mount" --selected-source-offline
    cp -c "$task_output/test.ntfs" "$task_output/other.ntfs"
    "$task_root/ntfs/NTFS3G/.build-native/ntfs-3g-2026.7.7/ntfsprogs/ntfslabel" --new-serial "$task_output/other.ntfs"
    mount_fixture "$task_output/other.ntfs"
    "$task_output/transfer-tests" "$task_output/mount" --selected-source-wrong
    hdiutil detach "$task_device"
    task_device=
    mkfile -n 64m "$task_output/spacer.raw"
    task_peer=$(hdiutil attach -nomount -imagekey diskimage-class=CRawDiskImage -plist "$task_output/spacer.raw" | plutil -extract system-entities.0.dev-entry raw -o - -)
    case "$task_peer" in /dev/disk[0-9]*) ;; *) echo "Unexpected spacer image device" >&2; exit 1;; esac
    test "$(diskutil info -plist "$task_peer" | plutil -extract VirtualOrPhysical raw -o - -)" = Virtual
    test "$(diskutil info -plist "$task_peer" | plutil -extract BusProtocol raw -o - -)" = "Disk Image"
    mount_fixture "$task_output/test.ntfs"
    "$task_output/transfer-tests" "$task_output/mount" --selected-source-resume
    exit
fi
if test "${1-}" = --active-disconnect || test "${1-}" = --detach-before-selection; then
    OC_TEST_NTFS_DEVICE="$task_device" "$task_output/transfer-tests" "$task_output/mount" "--fskit${1}"
    hdiutil detach "$task_device"
    task_device=
    "$task_output/transfer-tests" "$task_output/mount" --fskit-offline
    mount_fixture "$task_output/test.ntfs"
    "$task_output/transfer-tests" "$task_output/mount" --fskit-remounted
    exit
fi
if test "${1-}" = --exfat-peer; then
    mkdir "$task_output/peer"
    mkfile -n 64m "$task_output/peer.raw"
    mount_exfat_peer format
    "$task_output/transfer-tests" "$task_output/mount" --exfat-peer
    hdiutil detach "$task_device"
    task_device=
    "$task_output/transfer-tests" "$task_output/mount" --exfat-peer-offline
    hdiutil detach "$task_peer"
    task_peer=
    mount_exfat_peer existing
    mount_fixture "$task_output/test.ntfs"
    "$task_output/transfer-tests" "$task_output/mount" --exfat-peer-resume
    exit
fi
"$task_output/transfer-tests" "$task_output/mount"
hdiutil detach "$task_device"
task_device=
"$task_output/transfer-tests" "$task_output/mount" --offline
if test "${1-}" = --wrong-volume; then
    # A byte-for-byte copy of the paused fixture, with an independent NTFS
    # serial. The wrong medium deliberately contains matching journal paths.
    cp -c "$task_output/test.ntfs" "$task_output/other.ntfs"
    "$task_root/ntfs/NTFS3G/.build-native/ntfs-3g-2026.7.7/ntfsprogs/ntfslabel" --new-serial "$task_output/other.ntfs"
    mount_fixture "$task_output/other.ntfs"
    "$task_output/transfer-tests" "$task_output/mount" --wrong-volume
    hdiutil detach "$task_device"
    task_device=
fi
mount_fixture "$task_output/test.ntfs"
"$task_output/transfer-tests" "$task_output/mount" --resume
