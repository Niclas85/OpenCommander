#!/bin/sh
# Uses only newly created virtual disk images and local private journals.
set -eu
root=$(mktemp -d /private/tmp/OpenCommander-ExFATCopy-XXXXXX)
echo "EXFAT_FIXTURE $root"
primaryDevice=
peerDevice=
cleanup() {
    status=$?
    if test -n "$peerDevice"; then hdiutil detach "$peerDevice"; fi
    if test -n "$primaryDevice"; then hdiutil detach "$primaryDevice"; fi
    if test "$status" -eq 0; then rm -rf -- "$root"; fi
}
trap cleanup EXIT
mkdir "$root/mount" "$root/peer"
for name in test peer wrong; do mkfile -n 64m "$root/$name.raw"; done
attach() {
    imagePath=$1
    hdiutil attach -nomount -imagekey diskimage-class=CRawDiskImage -plist "$imagePath" > "$root/attach.plist"
    candidate=$(plutil -extract system-entities.0.dev-entry raw -o - "$root/attach.plist")
    printf '%s\n' "$candidate" | grep -Eq '^/dev/disk[0-9]+$'
    hdiutil info -plist > "$root/images.plist"
    python3 - "$imagePath" "$candidate" "$root/images.plist" <<'PY'
from pathlib import Path
import plistlib
import sys

image_path, device, listing = Path(sys.argv[1]), sys.argv[2], Path(sys.argv[3])
images = plistlib.loads(listing.read_bytes())["images"]
assert any(Path(image["image-path"]).resolve() == image_path
           and [entity["dev-entry"] for entity in image["system-entities"]] == [device]
           for image in images)
PY
    diskutil info -plist "$candidate" > "$root/disk.plist"
    test "$(plutil -extract VirtualOrPhysical raw -o - "$root/disk.plist")" = Virtual
    test "$(plutil -extract BusProtocol raw -o - "$root/disk.plist")" = "Disk Image"
    test "$(plutil -extract TotalSize raw -o - "$root/disk.plist")" = 67108864
    printf '%s\n' "$candidate"
}
repo=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$repo/ios"
mount_exfat_fixture() {
    # Disk Arbitration selects the system exFAT implementation, including FSKit.
    diskutil mount -mountOptions nosuid,nodev,noowners -mountPoint "$2" "$1"
}
entry=tests/ExFATCopyTests/main.swift
if [ "${1:-}" = --trash ]; then entry=tests/DesktopTrashTests/main.swift; fi
swiftc -j 1 -D OPENCOMMANDER_NAS OpenCommander/CommanderProfile.swift \
    OpenCommander/Localization.swift OpenCommander/FileOperationSafety.swift OpenCommander/DurableFileCopy.swift \
    OpenCommander/VolumeIdentity.swift OpenCommander/DurableTreeTransfer.swift OpenCommander/NASExclusiveCopy.swift \
    OpenCommander/DurableTransferQueue.swift \
    OpenCommander/DesktopTrash.swift "$entry" -o "$root/exfat-tests"
primaryDevice=$(attach "$root/test.raw")
/sbin/newfs_exfat -I 0x71000101 -v OCEXFAT "$primaryDevice"
if [ "${1:-}" = --trash ]; then
    mount_exfat_fixture "$primaryDevice" "$root/mount"
    "$root/exfat-tests" "$root" --trash
    exit 0
fi
peerDevice=$(attach "$root/peer.raw")
/sbin/newfs_exfat -I 0x71000102 -v OCPEER "$peerDevice"
mount_exfat_fixture "$primaryDevice" "$root/mount"
mount_exfat_fixture "$peerDevice" "$root/peer"
"$root/exfat-tests" "$root" prepare
hdiutil detach "$peerDevice"
peerDevice=
peerDevice=$(attach "$root/wrong.raw")
/sbin/newfs_exfat -I 0x71000103 -v OCWRONG "$peerDevice"
mount_exfat_fixture "$peerDevice" "$root/peer"
"$root/exfat-tests" "$root" wrong-volume
hdiutil detach "$peerDevice"
peerDevice=
hdiutil detach "$primaryDevice"
primaryDevice=
primaryDevice=$(attach "$root/test.raw")
peerDevice=$(attach "$root/peer.raw")
mount_exfat_fixture "$primaryDevice" "$root/mount"
mount_exfat_fixture "$peerDevice" "$root/peer"
"$root/exfat-tests" "$root" resume
hdiutil detach "$primaryDevice"
primaryDevice=
# macOS exposes decomposed names through the mount. Verify the name entries
# written to the image independently of Foundation and the mounted driver.
python3 - "$root/test.raw" <<'PY'
from pathlib import Path
import mmap
import sys

with Path(sys.argv[1]).open("rb") as source, mmap.mmap(source.fileno(), 0, access=mmap.ACCESS_READ) as image:
    for name in ("Grüße", "Café %25.txt"):
        encoded = name.encode("utf-16-le")
        # The exFAT File Name secondary entry starts with type 0xC1 and
        # GeneralSecondaryFlags 0. These short names fit in one 32-byte entry.
        entry = b"\xc1\x00" + encoded.ljust(30, b"\x00")
        offset = image.find(entry)
        assert offset >= 0 and offset % 32 == 0, f"Missing on-disk exFAT name: {name!r}"
print("PASS on-disk exFAT UTF-16 directory and file names match the original spelling")
PY
