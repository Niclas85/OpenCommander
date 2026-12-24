#!/bin/bash
# Repackage the verified Ubuntu candidate. Do not copy the installed user tree.
set -euo pipefail
umask 022
archive=$(realpath "${1:?Expected the verified tar.gz}")
out=${2:?Expected an output directory}
version='0.3.25~rc13-1~ubuntu24.04.1'
digest=c262b617503ea578fdc4db42a66b49ecdac9abf2f2b5f2f703606686ac6d821d
test "$(dpkg --print-architecture)" = amd64
test "$(sha256sum < "$archive" | cut -d' ' -f1)" = "$digest"
mkdir -p "$out"
dest="$out/opencommander_${version}_amd64.deb"
test ! -e "$dest"
work=$(mktemp -d "$out/.deb.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
root="$work/root"
app="$root/usr/lib/opencommander"
install -d "$root"/{DEBIAN,usr/{bin,lib,share/{applications,doc/opencommander,pixmaps}}}
tar -xzf "$archive" -C "$root/usr/lib" --no-same-owner
# The private QA build contains a desktop OAuth client. Public packages
# rely on runtime defaults or an individually configured client.
rm -- "$app/_internal/opencommander/assets/google-oauth.json"
rm -- "$app/install-local.sh"
test -x "$app/opencommander"
test -z "$(find "$app" -type f \( -name '*oauth*.json' -o -name 'rclone.conf' -o -name '*.key' \) -print -quit)"
find "$app" -type d -exec chmod 755 {} +
find "$app" -type f -perm /111 -exec chmod 755 {} +
find "$app" -type f ! -perm /111 -exec chmod 644 {} +
ln -s ../lib/opencommander/opencommander "$root/usr/bin/opencommander"
install -m644 "$app/LICENSE" "$root/usr/share/doc/opencommander/copyright"
install -m644 "$app/_internal/opencommander/assets/opencommander.png" "$root/usr/share/pixmaps/opencommander.png"
cat > "$root/usr/share/applications/opencommander.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=OpenCommander
Comment=Two-pane file manager
Exec=/usr/bin/opencommander %u
Icon=opencommander
Terminal=false
MimeType=inode/directory;
Categories=System;FileManager;
StartupNotify=true
StartupWMClass=OpenCommander
EOF
cat > "$root/DEBIAN/control" <<EOF
Package: opencommander
Version: $version
Section: utils
Priority: optional
Architecture: amd64
Maintainer: OpenCommander contributors <noreply@github.com>
Homepage: https://github.com/Niclas85/OpenCommander
Installed-Size: $(du -sk "$root/usr" | cut -f1)
Depends: libc6 (>= 2.39), libgl1, libegl1, libxkbcommon0, libx11-6, libxcb1, libglib2.0-0t64, libfontconfig1, libdbus-1-3, libarchive13t64
Recommends: fuse3, gvfs-backends, xdg-utils, ffmpeg
Description: Two-pane file manager for Ubuntu
 Local, network and cloud file management with previews and a transfer queue.
EOF
(cd "$root"; find usr -type f -print0 | LC_ALL=C sort -z | xargs -0 md5sum > DEBIAN/md5sums)
export SOURCE_DATE_EPOCH=1798113600
dpkg-deb --root-owner-group --threads-max=2 -Zxz -z6 --build "$root" "$work/package.deb"
mv "$work/package.deb" "$dest"
sha256sum "$dest"
