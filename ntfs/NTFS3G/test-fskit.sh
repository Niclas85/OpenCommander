#!/bin/sh
# Run in the login user's context: FSKit approvals are per-user, not root's.
# Only a newly created 64 MiB disk image is ever mounted, never a user disk.
set -eu
test "$(id -u)" != 0 || { echo "Run as your normal user, not with sudo." >&2; exit 1; }
task_root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
task_usage() {
    echo "Usage: sh test-fskit.sh [--scratch-dir /absolute/test-directory] [--check-only|--diagnostic|--candidate /absolute/path/OpenCommander.app]" >&2
    exit 1
}
task_scratch=""
if test "${1:-}" = --scratch-dir; then
    test "$#" -ge 2 || task_usage
    case "$2" in /*) ;; *) task_usage ;; esac
    task_scratch=$(CDPATH= cd -P -- "$2" && pwd -P)
    test -w "$task_scratch" || { echo "Test scratch directory is not writable: $task_scratch" >&2; exit 1; }
    shift 2
fi
task_mode=${1:-}
task_app=/Applications/OpenCommander.app
case "$task_mode" in
    ""|--check-only|--diagnostic) test "$#" -le 1 || task_usage ;;
    --candidate)
        test "$#" -eq 2 || task_usage
        case "$2" in /*/OpenCommander.app) task_app=$2 ;; *) task_usage ;; esac
        test "$(plutil -extract CFBundleIdentifier raw -o - "$task_app/Contents/Info.plist")" = com.github.niklaus85.OpenCommander
        /usr/bin/codesign --verify --deep --strict "$task_app"
        ;;
    *) task_usage ;;
esac
# Discovery is advisory where FSClient omits a pluginkit-registered module.
task_type=openntfs
if test "$task_mode" = --diagnostic; then
    task_type=openntfsdiag
    task_extension='/Applications/OpenCommander NTFS Starttest.app/Contents/Extensions/OpenCommanderNTFSModule.appex'
    xcrun swift "$task_root/tests/signature_preflight.swift" --diagnostic "$task_extension"
    xcrun swift "$task_root/tests/fskit_preflight.swift" --diagnostic
else
    task_extension="$task_app/Contents/Extensions/OpenCommanderNTFSModule.appex"
    xcrun swift "$task_root/tests/signature_preflight.swift" "$task_extension"
    if test "$task_mode" = --candidate; then
        xcrun swift "$task_root/tests/fskit_preflight.swift" --candidate "$task_app"
    else
        xcrun swift "$task_root/tests/fskit_preflight.swift"
    fi
    task_type=$(plutil -extract EXAppExtensionAttributes.FSShortName raw -o - "$task_extension/Contents/Info.plist")
    case "$task_type" in openntfs|openntfs2) ;; *) echo "Unexpected normal module mount alias" >&2; exit 1 ;; esac
fi
test "$task_mode" != --check-only || exit 0
task_executable=$(plutil -extract CFBundleExecutable raw -o - "$task_extension/Contents/Info.plist")
task_module_id=$(plutil -extract CFBundleIdentifier raw -o - "$task_extension/Contents/Info.plist")
case "$task_executable" in
    ''|.|..|*/*) echo "Invalid FSKit extension executable name." >&2; exit 1 ;;
esac
task_binary="$task_extension/Contents/MacOS/$task_executable"
test -f "$task_binary"
task_binary_identity=$(stat -f '%d:%i' "$task_binary")
task_space_root=${task_scratch:-$task_root}
task_available_kib=$(df -Pk "$task_space_root" | awk 'END { print $4 }')
case "$task_available_kib" in
    ''|*[!0-9]*) echo "Cannot determine free disk space; stopping." >&2; exit 1 ;;
esac
test "$task_available_kib" -ge 524288 || {
    echo "At least 512 MiB free space is required at $task_space_root; available: $task_available_kib KiB. No image created." >&2
    exit 1
}
task_image_tests="$task_root/.build-native/image-tests"
task_mkntfs="$task_root/.build-native/ntfs-3g-2026.7.7/ntfsprogs/mkntfs"
if test -z "$task_scratch"; then
    sh "$task_root/build-engine.sh"
fi
test -x "$task_image_tests" && test -x "$task_mkntfs" || {
    echo "The native image tools are missing. Run sh test-engine.sh before using the FSKit test." >&2
    exit 1
}
task_fixture=$(mktemp -d "${task_scratch:-$task_root/.build-native}/fskit-fixture.XXXXXX")
task_image="$task_fixture/test.ntfs"
"$task_image_tests" "$task_image" "$task_mkntfs" --clean
# FSKit needs a local mountpoint outside Documents, even if the image lives
# on a separate scratch volume.
task_mount_fixture=$(mktemp -d /private/tmp/fskit-fixture.XXXXXX)
task_mount="$task_mount_fixture/mount"
mkdir "$task_mount"
task_disk=""
task_cleanup() {
    task_status=$?
    if test -n "$task_disk" && ! hdiutil detach "$task_disk"; then
        echo "Could not detach test image $task_image; inspect before retrying." >&2
        exit 1
    fi
    rmdir "$task_mount" "$task_mount_fixture"
    exit "$task_status"
}
trap task_cleanup EXIT
task_device_identifier() {
    task_device=$(plutil -extract system-entities.0.dev-entry raw -o - -)
    if ! printf '%s\n' "$task_device" | grep -Eq '^/dev/disk[0-9]+$'; then
        echo "Unexpected image device: $task_device" >&2
        return 1
    fi
    printf '%s\n' "$task_device"
}
task_attachment=$(hdiutil attach -nomount -imagekey diskimage-class=CRawDiskImage -plist "$task_image")
task_disk=$(printf '%s\n' "$task_attachment" | task_device_identifier)
task_virtual=$(diskutil info -plist "$task_disk" | plutil -extract VirtualOrPhysical raw -o - -)
task_protocol=$(diskutil info -plist "$task_disk" | plutil -extract BusProtocol raw -o - -)
task_size=$(diskutil info -plist "$task_disk" | plutil -extract TotalSize raw -o - -)
test "$task_virtual" = Virtual && test "$task_protocol" = "Disk Image" && test "$task_size" = 67108864
echo "Mounting only the NEW test image $task_image ($task_disk) in the login user's FSKit context."
if xcrun swift "$task_root/tests/run_bounded.swift" 45 \
    /sbin/mount -F -t "$task_type" -o nosuid,nodev,noowners "$task_disk" "$task_mount"; then
    :
else
    task_mount_status=$?
    echo "FSKit mount failed (exit $task_mount_status). No mounted write tests ran." >&2
    echo "Do not retry with sudo: root has a separate extension registry/approval context." >&2
    echo "For Operation not permitted, inspect the system log for file-mount denial at $task_mount." >&2
    echo "Fixture retained for diagnosis: $task_image" >&2
    exit "$task_mount_status"
fi
# Registration and the mount alias cannot distinguish builds that share a module
# identifier. Check the actual worker before running any mounted write tests.
task_workers=$(/bin/ps -awwx -o pid=,comm= | awk -v name="$task_executable" '$NF == name || substr($NF, length($NF)-length(name)) == "/" name { print $1 }')
test -n "$task_workers" || { echo "FSKit worker not found. No mounted write tests ran." >&2; exit 1; }
task_matched_worker=no
for task_pid in $task_workers; do
    task_worker=$(/bin/ps -ww -p "$task_pid" -o comm=)
    task_worker_info="${task_worker%/Contents/MacOS/*}/Contents/Info.plist"
    task_worker_id=$(plutil -extract CFBundleIdentifier raw -o - "$task_worker_info" 2>/dev/null || true)
    # The old openntfs module can be serving a different volume at the
    # same time as an openntfs2 candidate. Compare only like identities.
    if test -n "$task_worker_id" && test "$task_worker_id" != "$task_module_id"; then continue; fi
    if test ! -f "$task_worker" || test "$(stat -f '%d:%i' "$task_worker")" != "$task_binary_identity" ||
        ! /usr/sbin/lsof -a -p "$task_pid" -d txt -Fn -- "$task_binary" >/dev/null; then
        echo "A competing FSKit worker is active (PID $task_pid): $task_worker" >&2
        echo "The test cannot attribute the mount to the requested extension. No mounted write tests ran." >&2
        exit 1
    fi
    task_matched_worker=yes
    echo "PASS exact signed FSKit worker (PID $task_pid): $task_worker"
done
test "$task_matched_worker" = yes || { echo "No worker for $task_module_id. No mounted write tests ran." >&2; exit 1; }
xcrun swift "$task_root/tests/mounted_tests.swift" "$task_mount"
# Verify persisted bytes using a different NTFS implementation after teardown.
hdiutil detach "$task_disk"
task_disk=""
task_attachment=$(hdiutil attach -readonly -nobrowse -mountpoint "$task_mount" \
    -imagekey diskimage-class=CRawDiskImage -plist "$task_image")
task_disk=$(printf '%s\n' "$task_attachment" | task_device_identifier)
xcrun swift "$task_root/tests/verify_reopened.swift" "$task_mount"
