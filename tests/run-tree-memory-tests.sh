#!/bin/sh
# Explicit large-tree acceptance, isolated source/target only; retained evidence.
set -eu
task_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
task_output=$(mktemp -d /private/tmp/OpenCommander-TreeMemoryBuild-XXXXXX)
task_fixture=/private/tmp/OpenCommander-TreeMemory-$(uuidgen)
mkdir "$task_fixture"
echo "TREE_MEMORY_BUILD $task_output"
echo "TREE_MEMORY_FIXTURE $task_fixture"
swiftc "$task_root/ios/OpenCommander/CommanderProfile.swift" "$task_root/ios/OpenCommander/Localization.swift" \
    "$task_root/ios/OpenCommander/FileOperationSafety.swift" \
    "$task_root/ios/OpenCommander/DurableFileCopy.swift" \
    "$task_root/ios/OpenCommander/VolumeIdentity.swift" \
    "$task_root/ios/OpenCommander/DurableTreeTransfer.swift" \
    "$task_root/ios/tests/TreeMemoryTests/main.swift" -o "$task_output/tree-memory-tests"
"$task_output/tree-memory-tests" --fixed "$task_fixture"
swiftc "$task_root/ios/OpenCommander/CommanderProfile.swift" -parse-as-library "$task_root/ios/OpenCommander/Localization.swift" \
    "$task_root/ios/OpenCommander/FileOperationSafety.swift" \
    "$task_root/ios/tests/TreeMemoryTests/Streaming.swift" -o "$task_output/streaming-memory-tests"
"$task_output/streaming-memory-tests" "$task_fixture"
