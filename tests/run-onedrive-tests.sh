#!/bin/sh
set -eu
task_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
task_output=$(mktemp -d -t opencommander-onedrive-tests)
trap 'rm -f "$task_output/onedrive-tests"; rmdir "$task_output"' EXIT HUP INT TERM
# Serialize frontend jobs so the full fixture fits alongside the desktop app.
xcrun swiftc "$task_root/ios/OpenCommander/CommanderProfile.swift" -parse-as-library -j 1 -disable-batch-mode \
    "$task_root/ios/OpenCommander/CloudConnection.swift" \
    "$task_root/ios/OpenCommander/Localization.swift" \
    "$task_root/ios/OpenCommander/FileOperationSafety.swift" \
    "$task_root/ios/OpenCommander/SharedDirectoryReads.swift" \
    "$task_root/ios/OpenCommander/OneDriveClient.swift" \
    "$task_root/ios/OpenCommander/RemoteConnection.swift" \
    "$task_root/ios/OpenCommander/RemoteFileClient.swift" \
    "$task_root/ios/tests/OneDriveTests/OwnedFolders.swift" \
    "$task_root/ios/tests/OneDriveTests/BearerDeadline.swift" \
    "$task_root/ios/tests/OneDriveTests/UploadOutage.swift" \
    "$task_root/ios/tests/OneDriveTests/TransferIntegration.swift" \
    "$task_root/ios/tests/OneDriveTests/BrowserIntegration.swift" \
    "$task_root/ios/tests/OneDriveTests/OneDriveTests.swift" \
    -o "$task_output/onedrive-tests"
"$task_output/onedrive-tests" "$@"
