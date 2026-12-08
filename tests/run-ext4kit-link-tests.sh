#!/bin/sh
# The test formats only new files in its own temporary directory.
set -eu

if [ "$#" -ne 1 ]; then
    printf 'Usage: sh %s /path/to/Ext4Kit/Vendor/lwext4\n' "$0" >&2
    exit 2
fi

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
vendor=$(CDPATH= cd -- "$1" && pwd)
# lwext4 gitlink in Ext4Kit 0.1.2.
revision=837ef73f8221455cfd2747fa0e7fba930c86332b
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
trap 'exit 1' HUP INT TERM
mkdir "$scratch/source"
git -C "$vendor" archive --format=tar "$revision" > "$scratch/source.tar"
tar -xf "$scratch/source.tar" -C "$scratch/source"

compile() {
    "${CC:-cc}" -DCONFIG_USE_DEFAULT_CFG=1 -DCONFIG_DEBUG_PRINTF=0 -DCONFIG_HAVE_OWN_ERRNO=0 \
        -I"$scratch/source/include" -I"$scratch/source/blockdev/linux" \
        "$root/ios/tests/Ext4KitLinkTests/main.c" "$scratch/source/blockdev/linux/file_dev.c" \
        "$scratch/source"/src/ext4*.c -o "$scratch/$1"
}

compile original
(
    cd "$scratch/source"
    git apply --check "$root/ios/Ext4Kit/lwext4-inline-symlink-external-xattrs.patch"
    git apply "$root/ios/Ext4Kit/lwext4-inline-symlink-external-xattrs.patch"
)
compile patched

for block_size in 1024 4096; do
    image="$scratch/test-$block_size.ext4"
    "${MKE2FS:-mke2fs}" -q -F -t ext4 -I 256 -b "$block_size" \
        -O ^orphan_file,^metadata_csum_seed,^64bit "$image" "$((32 * 1024 * 1024 / block_size))"
    cp "$image" "$scratch/baseline.ext4"
    if "$scratch/original" "$scratch/baseline.ext4" > "$scratch/baseline.log" 2>&1; then
        printf 'The unpatched library unexpectedly passed (%s-byte blocks).\n' "$block_size" >&2
        exit 1
    fi
    if ! rg -q '^FAIL exact short link target with external xattrs$' "$scratch/baseline.log"; then
        cat "$scratch/baseline.log" >&2
        exit 1
    fi
    "$scratch/patched" "$image"
    "${E2FSCK:-e2fsck}" -f -n "$image"
    printf 'PASS reproduced and corrected with %s-byte blocks\n' "$block_size"
done
