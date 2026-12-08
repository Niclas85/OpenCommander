#!/bin/sh
set -eu
task_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
task_output=$(mktemp -d /private/tmp/OpenCommander-NASJournalBuild-XXXXXX)
echo "NAS_JOURNAL_BUILD $task_output"
swiftc "$task_root/ios/OpenCommander/CommanderProfile.swift" -D OPENCOMMANDER_NAS \
    "$task_root/ios/OpenCommander/Localization.swift" \
    "$task_root/ios/OpenCommander/FileOperationSafety.swift" \
    "$task_root/ios/OpenCommander/DurableFileCopy.swift" \
    "$task_root/ios/OpenCommander/VolumeIdentity.swift" \
    "$task_root/ios/OpenCommander/DurableTreeTransfer.swift" \
    "$task_root/ios/OpenCommander/NASExclusiveCopy.swift" \
    "$task_root/ios/tests/NASJournalTests/main.swift" -o "$task_output/nas-journal-tests"
"$task_output/nas-journal-tests" "$@"
