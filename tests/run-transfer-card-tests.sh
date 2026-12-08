#!/bin/sh
set -eu
task_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
task_output=$(mktemp -d /private/tmp/OpenCommander-TransferCardBuild-XXXXXX)
echo "TRANSFER_CARD_BUILD $task_output"
swiftc "$task_root/ios/OpenCommander/CommanderProfile.swift" -D OPENCOMMANDER_NAS -parse-as-library "$task_root/ios/OpenCommander/Localization.swift" \
    "$task_root/ios/OpenCommander/FileOperationSafety.swift" \
    "$task_root/ios/OpenCommander/CommanderPrivateStore.swift" \
    "$task_root/ios/OpenCommander/CommanderHistoryStore.swift" \
    "$task_root/ios/OpenCommander/CloudTransferQueue.swift" \
    "$task_root/ios/OpenCommander/DurableFileCopy.swift" \
    "$task_root/ios/OpenCommander/NASExclusiveCopy.swift" \
    "$task_root/ios/OpenCommander/VolumeIdentity.swift" \
    "$task_root/ios/OpenCommander/DurableTreeTransfer.swift" \
    "$task_root/ios/OpenCommander/DurableTransferQueue.swift" \
    "$task_root/ios/OpenCommander/TransferCard.swift" \
    "$task_root/ios/tests/TransferCardTests/main.swift" -o "$task_output/transfer-card-tests"
"$task_output/transfer-card-tests"
