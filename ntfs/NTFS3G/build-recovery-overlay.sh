#!/bin/sh
# Laboratory-only replay sandbox: source fd read-only, writes to bounded RAM.
set -eu
task_root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
task_sanitizers=${OPENCOMMANDER_NTFS_PARSER_SANITIZERS:-address,undefined}
case "$task_sanitizers" in
    address,undefined|undefined) ;;
    *) echo 'OPENCOMMANDER_NTFS_PARSER_SANITIZERS must be address,undefined or undefined' >&2; exit 64 ;;
esac
sh "$task_root/build-engine.sh"
task_source="$task_root/.build-native/ntfs-3g-2026.7.7"
task_build="$task_root/.build-native/recovery-overlay-build"
mkdir -p "$task_build"
# Patch a generated build copy only; the pinned vendor archive stays intact.
patch -s -F 0 -o "$task_build/ntfsrecover.c" "$task_source/ntfsprogs/ntfsrecover.c" "$task_root/recovery-parser.patch"
clang -O2 -g -mmacosx-version-min=15.4 -DHAVE_CONFIG_H \
    -Dmain=nk_overlay_recovery_main -Dntfs_mount=nk_overlay_mount -Dfopen=nk_overlay_fopen \
    -I"$task_source" -I"$task_source/include" -I"$task_source/include/ntfs-3g" -I"$task_source/ntfsprogs" \
    -c "$task_build/ntfsrecover.c" -o "$task_build/ntfsrecover-overlay-entry.o"
clang -O2 -g -mmacosx-version-min=15.4 -DHAVE_CONFIG_H \
    -I"$task_source" -I"$task_source/include" -I"$task_source/include/ntfs-3g" \
    "$task_root/tests/recovery_overlay.c" "$task_source/ntfsprogs/playlog.c" \
    "$task_source/ntfsprogs/utils.c" "$task_build/ntfsrecover-overlay-entry.o" \
    "$task_source/libntfs-3g/.libs/libntfs-3g.a" -framework CoreFoundation \
    -o "$task_build/recovery-overlay.next"
clang -O1 -g "-fsanitize=$task_sanitizers" -fno-sanitize-recover=all -fno-omit-frame-pointer \
    -mmacosx-version-min=15.4 -DHAVE_CONFIG_H \
    -I"$task_build" -I"$task_source" -I"$task_source/include" -I"$task_source/include/ntfs-3g" -I"$task_source/ntfsprogs" \
    "$task_root/tests/recovery_parser_tests.c" "$task_source/ntfsprogs/playlog.c" "$task_source/ntfsprogs/utils.c" \
    "$task_source/libntfs-3g/.libs/libntfs-3g.a" -framework CoreFoundation \
    -o "$task_build/recovery-parser-tests"
echo "Running recovery parser tests with sanitizers: $task_sanitizers"
if xcrun swift "$task_root/tests/run_bounded.swift" 20 "$task_build/recovery-parser-tests"; then
    mv "$task_build/recovery-overlay.next" "$task_root/.build-native/recovery-overlay"
else
    task_status=$?
    if test "$task_status" = 124; then
        echo 'NTFS recovery parser test timed out. If AddressSanitizer stalls before main, use an Xcode toolchain with a compatible runtime.' >&2
    fi
    exit "$task_status"
fi
