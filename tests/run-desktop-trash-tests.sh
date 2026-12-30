#!/bin/sh
set -eu
cd "$(dirname "$0")/../ios"
tmp=$(mktemp -d /private/tmp/oc-trash.XXXXXXXX)
trap 'rm -rf -- "$tmp"' EXIT HUP INT TERM
swiftc -j 2 -D OPENCOMMANDER_NAS OpenCommander/CommanderProfile.swift OpenCommander/DurableFileCopy.swift \
 OpenCommander/NASExclusiveCopy.swift OpenCommander/VolumeIdentity.swift OpenCommander/Localization.swift \
 OpenCommander/FileOperationSafety.swift OpenCommander/DurableTreeTransfer.swift OpenCommander/DurableTransferQueue.swift \
 OpenCommander/DesktopTrash.swift tests/DesktopTrashTests/main.swift -o "$tmp/test"
"$tmp/test" "$tmp"
