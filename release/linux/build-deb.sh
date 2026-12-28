#!/bin/bash
# Repackage the verified Ubuntu candidate. Do not copy the installed user tree.
set -euo pipefail
umask 022
archive=$(realpath "${1:?Expected the verified tar.gz}")
out=${2:?Expected an output directory}
version=${3:?Expected a Debian package version}
digest=${4:?Expected the verified SHA-256 of the input archive}
case ${5:-modern} in
    modern) system_libraries='libc6 (>= 2.39), libglib2.0-0t64, libarchive13t64' ;;
    legacy)
        system_libraries='libc6 (>= 2.35), libglib2.0-0, libarchive13, libxrandr2'
        python_license=${6:?Expected the license file of the bundled compatibility Python}
        test -s "$python_license"
        ;;
    *) printf '%s\n' 'Expected Debian dependency profile modern or legacy' >&2; exit 1 ;;
esac
dpkg --validate-version "$version"
[[ $version =~ ^[0-9][a-zA-Z0-9.+~-]*$ ]]
[[ $digest =~ ^[a-f0-9]{64}$ ]]
architecture=${OPENCOMMANDER_DEB_ARCH:-$(dpkg --print-architecture)}
case "$architecture" in
    amd64) elf_machine='Advanced Micro Devices X86-64' ;;
    arm64)
        elf_machine='AArch64'
        ;;
    *) printf 'Unsupported Debian architecture: %s\n' "$architecture" >&2; exit 1 ;;
esac
test "$(sha256sum < "$archive" | cut -d' ' -f1)" = "$digest"
mkdir -p "$out"
dest="$out/opencommander_${version}_${architecture}.deb"
qt_dest="$out/opencommander-qt_${version}_${architecture}.deb"
test ! -e "$dest"
test ! -e "$qt_dest"
work=$(mktemp -d "$out/.deb.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
root="$work/root"
app="$root/usr/lib/opencommander"
install -d "$root"/{DEBIAN,usr/{bin,lib,share/{applications,doc/opencommander,pixmaps}}}
tar -xzf "$archive" -C "$root/usr/lib" --no-same-owner
# Refuse credentials in input release archives.
rm -- "$app/install-local.sh"
test -x "$app/opencommander"
actual_machine=$(LC_ALL=C readelf -h "$app/opencommander" | sed -n 's/^[[:space:]]*Machine:[[:space:]]*//p')
test "$actual_machine" = "$elf_machine"
test -z "$(find "$app" -type f \( -name '*oauth*.json' -o -name 'rclone.conf' -o -name '*.key' \) -print -quit)"
find "$app" -type d -exec chmod 755 {} +
find "$app" -type f -perm /111 -exec chmod 755 {} +
find "$app" -type f ! -perm /111 -exec chmod 644 {} +
ln -s ../lib/opencommander/opencommander "$root/usr/bin/opencommander"
install -m644 "$app/LICENSE" "$root/usr/share/doc/opencommander/copyright"
if [[ -n ${python_license:-} ]]; then
    install -m644 "$python_license" "$root/usr/share/doc/opencommander/copyright-python"
fi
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
Architecture: $architecture
Maintainer: OpenCommander contributors <noreply@github.com>
Homepage: https://github.com/Niclas85/OpenCommander
Installed-Size: $(du -sk "$root/usr" | cut -f1)
Depends: opencommander-qt (= $version), python3, python3-gi, gir1.2-secret-1, $system_libraries, libgl1, libegl1, libxkbcommon0, libx11-6, libxcb1, libfontconfig1, libdbus-1-3
Recommends: fuse3, gvfs-backends, xdg-utils, ffmpeg
Description: Two-pane file manager for Linux
 Local, network and cloud file management with previews and a transfer queue.
EOF
qt="$work/qt"
runtime=usr/lib/opencommander/_internal
test -x "$root/$runtime/opencommander/secret_bridge.py"
install -d "$qt/DEBIAN" "$qt/$runtime" "$qt/usr/share/doc/opencommander-qt"
mv "$root/$runtime/PySide6" "$qt/$runtime/"
install -m644 "$app/LICENSE" "$qt/usr/share/doc/opencommander-qt/copyright"
sed -i "s/^Installed-Size:.*/Installed-Size: $(du -sk "$root/usr" | cut -f1)/" "$root/DEBIAN/control"
cat > "$qt/DEBIAN/control" <<EOF
Package: opencommander-qt
Version: $version
Section: utils
Priority: optional
Architecture: $architecture
Maintainer: OpenCommander contributors <noreply@github.com>
Homepage: https://github.com/Niclas85/OpenCommander
Installed-Size: $(du -sk "$qt/usr" | cut -f1)
Description: Private Qt runtime for OpenCommander
EOF
if [[ $architecture == arm64 && ${5:-modern} == legacy ]]; then
    install -m644 "$app/licenses/qt6-image-formats-plugins-copyright" \
        "$qt/usr/share/doc/opencommander-qt/copyright-qt6-image-formats-plugins"
    printf '%s\n' 'Depends: libwebp7, libwebpdemux2, libwebpmux3' >> "$qt/DEBIAN/control"
fi
for package in root qt; do
    (
        cd "$work/$package"
        find usr -type f -print0 | LC_ALL=C sort -z | xargs -0 md5sum > DEBIAN/md5sums
    )
done
dpkg_options=(--root-owner-group -Zxz -z5)
if [[ $(dpkg-deb --help) == *--threads-max* ]]; then
    dpkg_options+=(--threads-max=2)
fi
dpkg-deb "${dpkg_options[@]}" --build "$root" "$work/package.deb" &
app_build=$!
dpkg-deb "${dpkg_options[@]}" --build "$qt" "$work/qt.deb" &
qt_build=$!
wait "$app_build"
wait "$qt_build"
mv "$work/package.deb" "$dest"
mv "$work/qt.deb" "$qt_dest"
sha256sum "$dest" "$qt_dest"
