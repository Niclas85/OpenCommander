#!/bin/sh
# Builds an isolated debug app and signs only its disposable local products.
# No Apple account/profile registration or production app installation is needed.
set -eu
task_check_only=false
task_workspace=/tmp
task_selection=OpenCommanderUITests/MacDesktopParityTests
usage() {
    echo "Usage: $0 [--check-only] [--workspace existing-directory] [--test testMethodName]" >&2
    exit 2
}
while [ "$#" -gt 0 ]; do
    case "$1" in
        --check-only) task_check_only=true; shift ;;
        --workspace)
            [ "$#" -ge 2 ] && [ -n "$2" ] || usage
            task_workspace=$2
            shift 2
            ;;
        --test)
            [ "$#" -ge 2 ] || usage
            case "$2" in
                *[!a-zA-Z0-9_]*|test) usage ;;
                test*) task_selection="OpenCommanderUITests/MacDesktopParityTests/$2" ;;
                *) usage ;;
            esac
            shift 2
            ;;
        *) usage ;;
    esac
done
# A locked console cannot deliver visible UI evidence even when Automation
# Mode is enabled. Check before compiling and leave unlocking to the user.
task_screen=$(xcrun swift -e '
import CoreGraphics
import Foundation
let session = CGSessionCopyCurrentDictionary() as? [String: Any]
print((session?["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue == true ? "locked" : "not reported locked")
') || {
    echo "Cannot inspect the macOS graphical session. No build or test started." >&2
    exit 78
}
if test "$task_screen" = locked; then
    echo "The Mac screen is locked. Unlock the console before running visible App tests. No build or test started." >&2
    exit 78
fi
# Read the actual UI-automation policy before spending time/disk on a build.
# Never alter it here. An attended run can explicitly allow XCTest to ask for
# the normal authentication; this does not remove or bypass that prompt.
task_automation=$(LC_ALL=C /usr/bin/automationmodetool 2>&1) || {
    echo "Cannot determine macOS UI-automation readiness. No build or test started." >&2
    exit 78
}
printf '%s\n' "$task_automation"
case "$task_automation" in
    *"Automation Mode is disabled."*"requires user authentication"*)
        if test "$task_check_only" = true || test "${OPENCOMMANDER_ALLOW_INTERACTIVE_UI_AUTH:-0}" != 1; then
            echo "UI tests need macOS user authentication. No build or functional test started." >&2
            echo "For an attended run with the normal system prompt, set OPENCOMMANDER_ALLOW_INTERACTIVE_UI_AUTH=1." >&2
            exit 78
        fi
        ;;
esac
if test "$task_check_only" = true; then exit 0; fi
task_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
task_workspace=$(CDPATH= cd -- "$task_workspace" && pwd -P)
task_build=$(mktemp -d "$task_workspace/OpenCommander-MacUITests.XXXXXX")
task_id=com.github.niklaus85.OpenCommander.MacUITests
task_arch=$(uname -m)
case "$task_arch" in arm64|x86_64) ;; *) echo "Unsupported Mac architecture: $task_arch" >&2; exit 2 ;; esac
cd "$task_root"
xcodebuild build-for-testing -project ios/OpenCommander.xcodeproj -scheme OpenCommander \
    -destination "platform=macOS,variant=Mac Catalyst,arch=$task_arch" -derivedDataPath "$task_build" \
    -clonedSourcePackagesDirPath "$task_build/SourcePackages" -packageCachePath "$task_build/PackageCache" \
    -jobs 1 COMPILER_INDEX_STORE_ENABLE=NO 'OTHER_SWIFT_FLAGS=$(inherited) -j1 -disable-batch-mode' \
    OPENCOMMANDER_APP_BUNDLE_IDENTIFIER="$task_id" CODE_SIGNING_ALLOWED=NO REGISTER_APP_WITH_LAUNCH_SERVICES=NO
task_products="$task_build/Build/Products/Debug-maccatalyst"
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$task_products/OpenCommander.app/Contents/Info.plist")" = "$task_id"
# A UI-only clone must not advertise the production FSShortName (openntfs).
# Launch Services otherwise lets its disabled, ad-hoc FSKit extension shadow
# the installed driver's module, breaking even isolated NTFS mount tests.
task_module="$task_products/OpenCommander.app/Contents/Extensions/OpenCommanderNTFSModule.appex"
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$task_module/Contents/Info.plist")" = "$task_id.NTFSModule"
mkdir "$task_build/DetachedExtensions"
mv "$task_module" "$task_build/DetachedExtensions/"
# Ad-hoc signing supports local UI checks, but Catalyst Keychain/OAuth needs
# a real profile and matching identity. Select both explicitly for auth tests.
if test -n "${OPENCOMMANDER_QA_SIGN_IDENTITY:-}${OPENCOMMANDER_QA_SIGN_PROFILE:-}"; then
    test -n "${OPENCOMMANDER_QA_SIGN_IDENTITY:-}" && test -n "${OPENCOMMANDER_QA_SIGN_PROFILE:-}"
    python3 scripts/sign-macos-auth-qa.py "$task_products/OpenCommander.app" \
        "$OPENCOMMANDER_QA_SIGN_IDENTITY" "$OPENCOMMANDER_QA_SIGN_PROFILE"
else
    codesign --force --deep --sign - "$task_products/OpenCommander.app"
fi
codesign --force --deep --sign - "$task_products/OpenCommanderUITests-Runner.app"
echo "UI test results are retained in $task_build/Logs/Test"
xcodebuild test-without-building -project ios/OpenCommander.xcodeproj -scheme OpenCommander \
    -destination "platform=macOS,variant=Mac Catalyst,arch=$task_arch" -derivedDataPath "$task_build" \
    -clonedSourcePackagesDirPath "$task_build/SourcePackages" -packageCachePath "$task_build/PackageCache" \
    -parallel-testing-enabled NO \
    "-only-testing:$task_selection" \
    OPENCOMMANDER_APP_BUNDLE_IDENTIFIER="$task_id" CODE_SIGNING_ALLOWED=NO REGISTER_APP_WITH_LAUNCH_SERVICES=NO
