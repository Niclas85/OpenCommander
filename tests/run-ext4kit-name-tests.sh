#!/bin/sh
set -eu

if [ "$#" -ne 1 ]; then
    printf 'Usage: sh %s /path/to/Ext4Kit\n' "$0" >&2
    exit 2
fi

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
vendor=$(CDPATH= cd -- "$1" && pwd)
version=30ab17e5e00d7ccc1f0a30e209e03d5795a2bd22

scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT HUP INT TERM
mkdir "$scratch/Ext4KitExtension"
for file in Ext4Item.swift Ext4Volume.swift; do
    git -C "$vendor" show "$version:Ext4KitExtension/$file" > "$scratch/Ext4KitExtension/$file"
done

test_source="$root/ios/tests/Ext4KitNameTests/main.swift"
xcrun swiftc "$scratch/Ext4KitExtension/Ext4Item.swift" "$test_source" -o "$scratch/original"
if "$scratch/original" >"$scratch/original.log" 2>&1; then
    printf 'The unpatched fixture unexpectedly passed.\n' >&2
    exit 1
fi
rg -q '^FAIL cache resolves inode 60$' "$scratch/original.log"
printf 'PASS unpatched Ext4Kit reproduces inode alias\n'

(
    cd "$scratch"
    git apply --check "$root/ios/Ext4Kit/ext4kit-v0.1.2-byte-exact-names.patch"
    git apply "$root/ios/Ext4Kit/ext4kit-v0.1.2-byte-exact-names.patch"
)
xcrun swiftc "$scratch/Ext4KitExtension/Ext4Item.swift" "$test_source" -o "$scratch/patched"
"$scratch/patched"
