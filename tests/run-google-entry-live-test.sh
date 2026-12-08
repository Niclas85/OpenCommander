#!/bin/sh
# Explicit owned fixture only; never starts a login or downloads a runtime.
set -eu
case "${1:-}" in --run-owned-fixture) ;; *) echo 'Pass --run-owned-fixture to authorize the disposable Google file check.' >&2; exit 64 ;; esac
task_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
task_fixture=$(mktemp -d /private/tmp/OpenCommander-GoogleEntryLive-XXXXXX)
echo "GOOGLE_ENTRY_OWNED_FIXTURE $task_fixture"
swiftc "$task_root/ios/OpenCommander/CommanderProfile.swift" -parse-as-library "$task_root/ios/OpenCommander/CloudConnection.swift" \
    "$task_root/ios/OpenCommander/CommanderPrivateStore.swift" \
    "$task_root/ios/OpenCommanderMacBridge/CloudConfigurationLease.swift" \
    "$task_root/ios/OpenCommanderMacBridge/RcloneRuntime.swift" \
    "$task_root/ios/tests/LiveCloudTests/GoogleEntryLive.swift" -o "$task_fixture/google-entry-live"
"$task_fixture/google-entry-live" --run-owned-fixture "$task_fixture"
"$task_fixture/google-entry-live" --check-reopen "$task_fixture"
