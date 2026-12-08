#!/bin/sh
set -eu
task_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
task_dir=$(mktemp -d -t opencommander-panetab-tests)
trap 'rm -rf "$task_dir"' EXIT HUP INT TERM
xcrun swiftc \
    "$task_root/ios/OpenCommander/CommanderProfile.swift" \
    "$task_root/ios/OpenCommander/PaneTabs.swift" \
    "$task_root/ios/tests/PaneTabTests/main.swift" \
    -o "$task_dir/pane-tab-tests"
"$task_dir/pane-tab-tests"
