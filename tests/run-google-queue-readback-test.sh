#!/bin/sh
# Read only the UUID files listed in an existing native acceptance manifest.
# Does not create a login, change provider content or download a runtime.
set -eu
case "${1:-}" in --verify-owned-files|--verify-replacing-move|--verify-move-undo|--verify-directory-anchor) ;; *) echo 'Usage: --verify-owned-files OWN_NATIVE_FIXTURE' >&2; exit 64 ;; esac
test "$#" -eq 2
task_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
task_output=$(mktemp -d /private/tmp/OpenCommander-GoogleQueueReadback-XXXXXX)
echo "GOOGLE_QUEUE_READBACK_BUILD $task_output"
swiftc "$task_root/ios/OpenCommander/CommanderProfile.swift" -parse-as-library "$task_root/ios/OpenCommander/CloudConnection.swift" \
    "$task_root/ios/OpenCommander/CommanderPrivateStore.swift" \
    "$task_root/ios/OpenCommanderMacBridge/CloudConfigurationLease.swift" \
    "$task_root/ios/OpenCommanderMacBridge/RcloneRuntime.swift" \
    "$task_root/ios/tests/LiveCloudTests/GoogleQueueReadback.swift" -o "$task_output/google-queue-readback"
"$task_output/google-queue-readback" "$1" "$2"
