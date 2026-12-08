#!/bin/sh
set -eu
task_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
task_output=$(mktemp -d /private/tmp/OpenCommander-CoordinatedQueueBuild-XXXXXX)
echo "COORDINATED_QUEUE_BUILD $task_output"
swiftc "$task_root/ios/OpenCommander/CommanderProfile.swift" -D OPENCOMMANDER_NAS -parse-as-library "$task_root/ios/OpenCommander/Localization.swift" \
    "$task_root/ios/OpenCommander/FileOperationSafety.swift" \
    "$task_root/ios/OpenCommander/CommanderPrivateStore.swift" \
    "$task_root/ios/OpenCommander/CloudTransferQueue.swift" \
    "$task_root/ios/OpenCommander/DurableFileCopy.swift" \
    "$task_root/ios/OpenCommander/NASExclusiveCopy.swift" \
    "$task_root/ios/OpenCommander/VolumeIdentity.swift" \
    "$task_root/ios/OpenCommander/DurableTreeTransfer.swift" \
    "$task_root/ios/OpenCommander/DurableTransferQueue.swift" \
    "$task_root/ios/tests/CoordinatedQueueTests/main.swift" -o "$task_output/coordinated-queue-tests"
"$task_output/coordinated-queue-tests"
