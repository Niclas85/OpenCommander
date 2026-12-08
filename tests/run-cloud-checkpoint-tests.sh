#!/bin/sh
set -eu
task_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
task_output=$(mktemp -d /private/tmp/OpenCommander-CloudCheckpointBuild-XXXXXX)
if test "${1:-}" != --build-only; then
    trap 'rm -rf "$task_output"' EXIT HUP INT TERM
fi
echo "CLOUD_CHECKPOINT_BUILD $task_output"
compile() {
    swiftc "$task_root/ios/OpenCommander/CommanderProfile.swift" -j 1 -disable-batch-mode -D OPENCOMMANDER_NAS -D CLOUD_CHECKPOINT_TESTS -parse-as-library "$task_root/ios/OpenCommander/CloudConnection.swift" \
    "$task_root/ios/OpenCommander/Localization.swift" \
    "$task_root/ios/OpenCommander/FileOperationSafety.swift" \
    "$task_root/ios/OpenCommander/SharedDirectoryReads.swift" \
    "$task_root/ios/OpenCommander/OneDriveClient.swift" \
    "$task_root/ios/OpenCommander/RemoteConnection.swift" \
    "$task_root/ios/OpenCommander/RemoteFileClient.swift" \
    "$task_root/ios/OpenCommander/CloudFileClient.swift" \
    "$task_root/ios/OpenCommander/OnlineUndo.swift" "$task_root/ios/OpenCommander/OnlineUndo/"*.swift \
    "$task_root/ios/OpenCommander/CommanderPrivateStore.swift" \
    "$task_root/ios/OpenCommander/CommanderHistoryStore.swift" \
    "$task_root/ios/OpenCommander/CloudTransferQueue.swift" \
    "$task_root/ios/OpenCommander/DurableTransferQueue.swift" \
    "$task_root/ios/OpenCommander/DurableFileCopy.swift" \
    "$task_root/ios/OpenCommander/VolumeIdentity.swift" \
    "$task_root/ios/OpenCommander/DurableTreeTransfer.swift" \
    "$task_root/ios/OpenCommander/NASExclusiveCopy.swift" \
    "$task_root/ios/OpenCommander/CloudDownloadPublication.swift" \
    "$task_root/ios/OpenCommander/CloudTransferCheckpoints.swift" \
    "$@" -o "$task_output/cloud-checkpoint-tests"
}
if test "${1:-}" = --icloud-download-only; then
    compile "$task_root/ios/tests/CloudCheckpointTests/ICloudDownload.swift"
    "$task_output/cloud-checkpoint-tests"
    exit
fi
if test "${1:-}" = --native-folder-download-resume-only; then
    cat > "$task_output/NativeFolderDownloadMain.swift" <<'SWIFT'
@main struct NativeFolderDownloadMain {
    @MainActor static func main() async throws {
        try await DownloadPublicationQA.resumeVerifiedGraphLeaves()
    }
}
SWIFT
    compile "$task_root/ios/tests/CloudCheckpointTests/Backend.swift" \
        "$task_root/ios/tests/CloudCheckpointTests/NativeGraph.swift" \
        "$task_root/ios/tests/CloudCheckpointTests/Downloads.swift" "$task_output/NativeFolderDownloadMain.swift"
    "$task_output/cloud-checkpoint-tests"
    exit
fi
if test "${1:-}" = --flat-move-retirement-only; then
    cat > "$task_output/FlatMoveRetirementMain.swift" <<'SWIFT'
@main struct FlatMoveRetirementMain {
    @MainActor static func main() async throws {
        try await FlatMoveRetirementQA.run()
    }
}
SWIFT
    compile "$task_root/ios/tests/CloudCheckpointTests/Backend.swift" \
        "$task_root/ios/tests/CloudCheckpointTests/FlatMoveRetirement.swift" \
        "$task_output/FlatMoveRetirementMain.swift"
    "$task_output/cloud-checkpoint-tests"
    exit
fi
if test "${1:-}" = --native-tree-readback-only || test "${1:-}" = --native-tree-recovery-only || test "${1:-}" = --native-flat-resume-only; then
    cat >"$task_output/NativeTreeReadbackMain.swift" <<'SWIFT'
import Foundation

@main struct NativeTreeReadbackMain {
    @MainActor static func main() async throws {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments == ["--native-tree-readback-only"] {
            try await NativeGraphQueueQA.treeReadbackBudget()
            try await NativeGraphQueueQA.latePublicationRace()
            try await NativeGraphQueueQA.createdFolderUndo()
        } else if arguments == ["--native-tree-recovery-only"] {
            try await NativeGraphQueueQA.treeProcessRecovery()
        } else if arguments == ["--native-flat-resume-only"] {
            try await NativeChunkQueueQA.flatUploadReceipt()
        } else if arguments.count == 3, arguments[0] == "--native-tree-crash-child" {
            try await NativeGraphQueueQA.crashChild(URL(fileURLWithPath: arguments[1]), phase: arguments[2])
        } else {
            throw CloudConnection.failure("cloud_invalid")
        }
    }
}
SWIFT
    compile "$task_root/ios/tests/CloudCheckpointTests/Backend.swift" \
        "$task_root/ios/tests/CloudCheckpointTests/NativeGraph.swift" "$task_root/ios/tests/CloudCheckpointTests/NativeChunks.swift" "$task_output/NativeTreeReadbackMain.swift"
    "$task_output/cloud-checkpoint-tests" "$1"
    exit
fi
compile \
    "$task_root/ios/tests/CloudCheckpointTests/Backend.swift" \
    "$task_root/ios/tests/CloudCheckpointTests/Downloads.swift" \
    "$task_root/ios/tests/CloudCheckpointTests/LocalAccess.swift" \
    "$task_root/ios/tests/CloudCheckpointTests/NativeGraph.swift" \
    "$task_root/ios/tests/CloudCheckpointTests/NativeSourceProviderDirectory.swift" \
    "$task_root/ios/tests/CloudCheckpointTests/NativeNativeDirectory.swift" \
    "$task_root/ios/tests/CloudCheckpointTests/NativeAtomicDirectory.swift" \
    "$task_root/ios/tests/CloudCheckpointTests/NativeChunks.swift" \
    "$task_root/ios/tests/CloudCheckpointTests/NativeReplacements.swift" \
    "$task_root/ios/tests/CloudCheckpointTests/FlatMoveRetirement.swift" \
    "$task_root/ios/tests/CloudCheckpointTests/NativeTreeReplacements.swift" \
    "$task_root/ios/tests/CloudCheckpointTests/NativeCrossDirectories.swift" \
    "$task_root/ios/tests/CloudCheckpointTests/CrossCopy.swift" \
    "$task_root/ios/tests/CloudCheckpointTests/NativeLocalCancellation.swift" \
    "$task_root/ios/tests/CloudCheckpointTests/ProviderDirectoryCopy.swift" \
    "$task_root/ios/tests/CloudCheckpointTests/ProviderDirectoryMove.swift" \
    "$task_root/ios/tests/CloudCheckpointTests/ProviderReplacementCancellation.swift" \
    "$task_root/ios/tests/CloudCheckpointTests/ProviderDirectoryProcess.swift" \
    "$task_root/ios/tests/CloudCheckpointTests/ProviderLocalDirectory.swift" \
    "$task_root/ios/tests/CloudCheckpointTests/ProviderLocalDirectoryCancellation.swift" \
    "$task_root/ios/tests/CloudCheckpointTests/GoogleRelocation.swift" \
    "$task_root/ios/tests/CloudCheckpointTests/ProviderRelocation.swift" \
    "$task_root/ios/tests/CloudCheckpointTests/main.swift"
if test "${1:-}" != --build-only; then
    "$task_output/cloud-checkpoint-tests" "$@"
fi
