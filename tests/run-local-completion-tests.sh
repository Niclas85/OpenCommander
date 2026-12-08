#!/bin/sh
set -eu
task_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
task_output=$(mktemp -d /private/tmp/OpenCommander-LocalCompletionBuild-XXXXXX)
echo "LOCAL_COMPLETION_BUILD $task_output"
swiftc "$task_root/ios/OpenCommander/CommanderProfile.swift" -D OPENCOMMANDER_NAS -parse-as-library "$task_root/ios/OpenCommander/Localization.swift" \
    "$task_root/ios/OpenCommander/FileOperationSafety.swift" \
    "$task_root/ios/OpenCommander/CommanderPrivateStore.swift" \
    "$task_root/ios/OpenCommander/CommanderHistoryStore.swift" \
    "$task_root/ios/OpenCommander/DurableFileCopy.swift" \
    "$task_root/ios/OpenCommander/NASExclusiveCopy.swift" \
    "$task_root/ios/OpenCommander/VolumeIdentity.swift" \
    "$task_root/ios/OpenCommander/DurableTreeTransfer.swift" \
    "$task_root/ios/OpenCommander/DurableTransferQueue.swift" \
    "$task_root/ios/tests/LocalCompletionTests/main.swift" -o "$task_output/local-completion-tests"
"$task_output/local-completion-tests"
