#!/bin/sh
# Read only the explicit native cross-profile fixture; no login/provider writes.
set -eu
case "${1:-}" in --verify-retained|--verify-undone) ;; *) exit 64 ;; esac
test "$#" -eq 2
task_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
task_output=$(mktemp -d /private/tmp/OpenCommander-GoogleCrossReadback-XXXXXX)
echo "GOOGLE_CROSS_READBACK_BUILD $task_output"
swiftc "$task_root/ios/OpenCommander/CommanderProfile.swift" -parse-as-library "$task_root/ios/OpenCommander/CloudConnection.swift" \
 "$task_root/ios/OpenCommander/CommanderPrivateStore.swift" \
 "$task_root/ios/OpenCommanderMacBridge/CloudConfigurationLease.swift" \
 "$task_root/ios/OpenCommanderMacBridge/RcloneRuntime.swift" \
 "$task_root/ios/tests/LiveCloudTests/GoogleCrossQueueReadback.swift" -o "$task_output/google-cross-readback"
"$task_output/google-cross-readback" "$1" "$2"
