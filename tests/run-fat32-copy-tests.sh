#!/bin/sh
set -eu
cd "$(dirname "$0")/../ios"
root=$(mktemp -d /private/tmp/OpenCommander-FAT32-XXXXXX)
mkdir "$root/mount"
swiftc -j 2 -D OPENCOMMANDER_NAS OpenCommander/CommanderProfile.swift \
    OpenCommander/Localization.swift OpenCommander/FileOperationSafety.swift OpenCommander/DurableFileCopy.swift \
    OpenCommander/VolumeIdentity.swift OpenCommander/DurableTreeTransfer.swift OpenCommander/NASExclusiveCopy.swift \
    OpenCommander/DurableTransferQueue.swift tests/FAT32CopyTests/main.swift -o "$root/test"
hdiutil create -size 100m -fs 'MS-DOS FAT32' -volname OCFAT -layout MBRSPUD -type SPARSE "$root/fat"
hdiutil attach "$root/fat.sparseimage" -mountpoint "$root/mount" -nobrowse
trap 'hdiutil detach "$root/mount" && rm -rf -- "$root"' EXIT
"$root/test" "$root"
