#!/bin/bash
set -euo pipefail
umask 022
release_dir=$(dirname "$(realpath "$0")")
archive=$(realpath "${1:?Pass the verified OpenCommander Linux release archive}")
destination=$(realpath "${2:?Pass an existing output directory}")
test "$(uname -m)" = x86_64
stage=$(mktemp -d)
trap 'rm -r -- "$stage"' EXIT
chmod 0755 "$stage"

mkdir -p "$stage"/{usr/lib,meta/gui,gnome-platform,gpu-2404,bin}
tar -xzf "$archive" --no-same-owner -C "$stage/usr/lib"
app="$stage/usr/lib/opencommander"
test -x "$app/opencommander"
test -x "$app/_internal/opencommander/secret_bridge.py"
test -z "$(find "$app" -name '*oauth*.json' -print -quit)"
install -m644 "$release_dir/snap/snap.yaml" "$stage/meta/snap.yaml"
install -m644 "$release_dir/snap/opencommander.desktop" "$stage/meta/gui/opencommander.desktop"
install -m644 "$app/_internal/opencommander/assets/opencommander.png" "$stage/meta/gui/icon.png"
install -m644 "$app/LICENSE" "$stage/meta/LICENSE"
install -m755 "$release_dir/snap/launch-opencommander" "$stage/bin/launch-opencommander"
snap pack --check-skeleton "$stage"
snap pack --compression=lzo "$stage" "$destination"
