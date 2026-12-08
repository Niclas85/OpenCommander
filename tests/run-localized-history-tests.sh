#!/bin/sh
set -eu
task_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
task_output=$(mktemp -d /private/tmp/OpenCommander-LocalizedHistoryBuild-XXXXXX)
echo "LOCALIZED_HISTORY_BUILD $task_output"
task_bundle="$task_output/LocalizationHistoryTests.app/Contents"
mkdir -p "$task_bundle/MacOS" "$task_bundle/Resources"
cat > "$task_bundle/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict><key>CFBundleExecutable</key><string>LocalizationHistoryTests</string><key>CFBundleIdentifier</key><string>vip.haenggi.OpenCommander.LocalizedHistoryTests</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
PLIST
cp "$task_root"/ios/OpenCommander/Localization-*.json "$task_bundle/Resources/"
swiftc "$task_root/ios/OpenCommander/CommanderProfile.swift" -parse-as-library "$task_root/ios/OpenCommander/Localization.swift" \
    "$task_root/ios/OpenCommander/FileOperationSafety.swift" \
    "$task_root/ios/tests/LocalizationHistoryTests/main.swift" -o "$task_bundle/MacOS/LocalizationHistoryTests"
"$task_bundle/MacOS/LocalizationHistoryTests"
# Successful runs need only their captured result and source/resource hashes.
# Keep a failed bundle for inspection; never clean another runner's directory.
shasum -a 256 "$task_bundle/MacOS/LocalizationHistoryTests" \
    "$task_root/ios/OpenCommander/Localization.swift" \
    "$task_root/ios/OpenCommander/FileOperationSafety.swift" \
    "$task_root/ios/tests/LocalizationHistoryTests/main.swift" \
    "$task_bundle"/Resources/Localization-*.json
case "$task_output" in /private/tmp/OpenCommander-LocalizedHistoryBuild-*) ;; *) exit 1 ;; esac
test ! -L "$task_output"
rm -r -- "$task_output"
echo "CLEANED_OWNED_LOCALIZED_HISTORY_BUILD $task_output"
