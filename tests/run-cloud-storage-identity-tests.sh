#!/bin/sh
set -eu
task_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
task_output=$(mktemp -d /private/tmp/OpenCommander-StorageIdentity-Build-XXXXXX)
trap 'rm -rf "$task_output"' EXIT HUP INT TERM
swiftc "$task_root/ios/OpenCommander/CommanderProfile.swift" -DREMOTE_TRANSPORT_TESTS "$task_root/ios/OpenCommander/CloudConnection.swift" \
    "$task_root/ios/OpenCommanderMacBridge/CloudConfigurationLease.swift" \
    "$task_root/ios/tests/CloudStorageIdentityTests/OneDrive.swift" \
    "$task_root/ios/tests/CloudStorageIdentityTests/Aliases.swift" \
    "$task_root/ios/tests/CloudStorageIdentityTests/Dropbox.swift" \
    "$task_root/ios/tests/CloudStorageIdentityTests/DropboxTransport.swift" \
    "$task_root/ios/tests/CloudStorageIdentityTests/GoogleEntry.swift" \
    "$task_root/ios/tests/CloudStorageIdentityTests/main.swift" -o "$task_output/storage-tests"
"$task_output/storage-tests"
