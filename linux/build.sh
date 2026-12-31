#!/bin/sh
set -eu
if [ "$(uname -s)" != Linux ]; then
    printf '%s\n' 'Build the Linux package on Linux with apt-get and dpkg-deb.' >&2
    exit 1
fi
task_root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
task_work=${OPENCOMMANDER_BUILD_ROOT:-"$task_root/build"}
task_dist=${OPENCOMMANDER_DIST_ROOT:-"$task_root/dist"}
task_artifacts=${OPENCOMMANDER_ARTIFACT_ROOT:-"$task_root/artifacts"}
mkdir -p "$task_work" "$task_dist" "$task_artifacts"
task_artifacts=$(CDPATH= cd -- "$task_artifacts" && pwd)
task_check_dir=$(mktemp -d "$task_artifacts/.package-check.XXXXXX")
trap 'rm -rf -- "$task_check_dir"' 0
trap 'exit 1' HUP INT TERM
task_source="$task_check_dir/source"
task_expected_commit=${OPENCOMMANDER_BUILD_COMMIT:-}
task_profile=${OPENCOMMANDER_BUILD_PROFILE:-standard}
case "$task_profile" in
    standard)
        task_requirements=requirements-dev.txt
        task_venv="$task_root/.venv"
        ;;
    legacy-arm64)
        test "$(uname -m)" = aarch64
        task_requirements=requirements-legacy-arm64.txt
        task_venv="$task_work/venv-legacy-arm64"
        ;;
    *) printf 'Unsupported Linux build profile: %s\n' "$task_profile" >&2; exit 1 ;;
esac
task_python="$task_venv/bin/python"
python3 "$task_root/../release/linux/stage-source.py" "$task_root/.." "$task_source" \
    --expect-commit "$task_expected_commit" > "$task_check_dir/SOURCE-REVISION.json"
if [ ! -x "$task_python" ]; then
    python3 -m venv "$task_venv"
fi
"$task_python" -m pip install --no-cache-dir -r "$task_source/$task_requirements"
# Supply Qt X11 helpers that can be absent on a minimal Linux build host.
# Extract the distribution packages privately without installing them.
task_x11_helpers='libxcb-cursor0:libxcb-cursor.so.0
libxcb-icccm4:libxcb-icccm.so.4
libxcb-keysyms1:libxcb-keysyms.so.1
libxcb-xkb1:libxcb-xkb.so.1
libxkbcommon-x11-0:libxkbcommon-x11.so.0
libxcb-image0:libxcb-image.so.0
libxcb-render-util0:libxcb-render-util.so.0
libxcb-res0:libxcb-res.so.0
libxcb-shape0:libxcb-shape.so.0
libxcb-util1:libxcb-util.so.1'
task_runtime="$task_check_dir/xcb-runtime"
mkdir -p "$task_runtime"
set --
for task_helper in $task_x11_helpers; do
    set -- "$@" "${task_helper%:*}"
done
(cd "$task_runtime" && apt-get download "$@")
for task_deb in "$task_runtime"/*.deb; do
    dpkg-deb -x "$task_deb" "$task_runtime/root"
done
task_archive=$("$task_python" -c 'import glob; print(glob.glob("/lib/*/libarchive.so.13")[0])')
# Build the private size-limited destination used by the GVFS FTP copy worker.
task_fuse_headers="$task_check_dir/fuse-headers"
mkdir -p "$task_fuse_headers"
(cd "$task_fuse_headers" && apt-get download libfuse3-dev)
dpkg-deb -x "$task_fuse_headers"/libfuse3-dev_*.deb "$task_fuse_headers"
cc -std=gnu11 -O2 -D_FILE_OFFSET_BITS=64 -I "$task_fuse_headers/usr/include/fuse3" \
    "$task_source/opencommander/gvfs_ftp_target.c" -l:libfuse3.so.3 -o "$task_check_dir/gvfs_ftp_target"
set --
for task_helper in $task_x11_helpers; do
    task_library=$(find "$task_runtime/root/usr/lib" -name "${task_helper#*:}" -print -quit)
    if [ ! -f "$task_library" ]; then
        printf 'Missing X11 runtime library: %s\n' "${task_helper#*:}" >&2
        exit 1
    fi
    set -- "$@" --add-binary "$task_library:."
done
if [ -n "${OPENCOMMANDER_GOOGLE_OAUTH_FILE:-}" ]; then
    task_oauth="$task_work/public-oauth/google-oauth.json"
    PYTHONPATH="$task_source" PYTHONDONTWRITEBYTECODE=1 "$task_python" -m opencommander.public_oauth \
        "$OPENCOMMANDER_GOOGLE_OAUTH_FILE" "$task_oauth"
    set -- "$@" --add-data "$task_oauth:opencommander/assets"
fi
for task_provider in onedrive dropbox; do
    case "$task_provider" in
        onedrive) task_oauth_source=${OPENCOMMANDER_ONEDRIVE_OAUTH_FILE:-} ;;
        dropbox) task_oauth_source=${OPENCOMMANDER_DROPBOX_OAUTH_FILE:-} ;;
    esac
    if [ -n "$task_oauth_source" ]; then
        task_oauth="$task_work/public-oauth/$task_provider-oauth.json"
        PYTHONPATH="$task_source" PYTHONDONTWRITEBYTECODE=1 "$task_python" -m opencommander.public_oauth \
            "$task_provider" "$task_oauth_source" "$task_oauth"
        set -- "$@" --add-data "$task_oauth:opencommander/assets"
    fi
done
PYTHONDONTWRITEBYTECODE=1 "$task_python" -m PyInstaller --noconfirm --clean --onedir \
    --name opencommander --workpath "$task_work" --distpath "$task_dist" \
    --specpath "$task_work" --paths "$task_source" \
    --add-data "$task_source/opencommander/assets:opencommander/assets" \
    --add-data "$task_source/opencommander/media_fetch.py:opencommander" \
    --add-data "$task_source/opencommander/gvfs_ftp_media.py:opencommander" \
    --add-binary "$task_check_dir/gvfs_ftp_target:opencommander" \
    --add-data "$task_source/opencommander/path_probe.py:opencommander" \
    --add-data "$task_source/opencommander/gio_bridge.py:opencommander" \
    --add-data "$task_source/opencommander/oauth_child.py:opencommander" \
    --add-data "$task_source/opencommander/transfer_store.py:opencommander" \
    --add-data "$task_source/opencommander/secret_bridge.py:opencommander" \
    --copy-metadata PySide6-Addons --copy-metadata PySide6-Essentials --copy-metadata shiboken6 --copy-metadata libarchive-c --copy-metadata ezdxf --copy-metadata numpy \
    --add-binary "$task_archive:." \
    "$@" \
    "$task_source/launcher.py"
task_bundle="$task_dist/opencommander"
# OpenSSH executes this bundled Python helper directly as SSH_ASKPASS.
chmod 0755 "$task_bundle/_internal/opencommander/secret_bridge.py"
cp "$task_root/README.md" "$task_root/CHANGELOG.md" "$task_root/PARITY.md" "$task_root/TESTING.md" "$task_root/THIRD-PARTY.md" "$task_root/install-local.sh" "$task_bundle/"
mkdir -p "$task_bundle/docs"
cp -R "$task_root/docs/handbuch" "$task_bundle/docs/handbuch"
cp -R "$task_root/docs/testplan" "$task_bundle/docs/testplan"
cp "$task_root/../docs/linux-abnahmefaelle.csv" "$task_root/../docs/linux-mac-regressions-nachtest.csv" \
    "$task_bundle/docs/testplan/"
cp -R "$task_root/../release/linux" "$task_bundle/docs/public-release"
cp "$task_root/../LICENSE" "$task_bundle/LICENSE"
cp -R "$task_root/licenses" "$task_bundle/licenses"
if [ "$task_profile" = legacy-arm64 ]; then
    # The ARM64 wheel's WebP plugin needs libwebp.so.6. Use Jammy's Qt 6
    # plugin with the distribution's maintained libwebp.so.7 instead.
    task_webp="$task_check_dir/webp"
    mkdir -p "$task_webp"
    (cd "$task_webp" && apt-get download qt6-image-formats-plugins:arm64=6.2.4-1)
    task_webp_deb="$task_webp/qt6-image-formats-plugins_6.2.4-1_arm64.deb"
    printf '%s  %s\n' e7b3220f783a1505f56f3dbbfca4fe4de0ec185ad190268ecf2c58f88b07912e \
        "$task_webp_deb" | sha256sum -c -
    dpkg-deb -x "$task_webp_deb" "$task_webp/root"
    install -m0755 "$task_webp/root/usr/lib/aarch64-linux-gnu/qt6/plugins/imageformats/libqwebp.so" \
        "$task_bundle/_internal/PySide6/Qt/plugins/imageformats/libqwebp.so"
    cp "$task_webp/root/usr/share/doc/qt6-image-formats-plugins/copyright" \
        "$task_bundle/licenses/qt6-image-formats-plugins-copyright"
    # PyInstaller may also collect these through FFmpeg. Resolve them from
    # the host so regular Ubuntu and Debian library updates apply.
    rm -f "$task_bundle/_internal"/libwebp.so.* "$task_bundle/_internal"/libwebpdemux.so.* \
        "$task_bundle/_internal"/libwebpmux.so.*
fi
for task_helper in $task_x11_helpers; do
    task_package=${task_helper%:*}
    cp "$task_runtime/root/usr/share/doc/$task_package/copyright" "$task_bundle/licenses/$task_package-copyright"
done
for task_package in libfuse3-3 libarchive13t64 libnettle8t64 libacl1 liblzma5 libzstd1 liblz4-1 libbz2-1.0 zlib1g libxml2 libssl3t64 libattr1; do
    if [ -f "/usr/share/doc/$task_package/copyright" ]; then
        cp "/usr/share/doc/$task_package/copyright" "$task_bundle/licenses/$task_package-copyright"
    fi
done
cp -R "$task_source" "$task_bundle/source"
cp "$task_check_dir/SOURCE-REVISION.json" "$task_bundle/"
if [ -n "${OPENCOMMANDER_QT_WAYLAND_RUNTIME:-}" ]; then
    python3 "$task_root/../release/linux/qt-wayland/stage-runtime.py" \
        "$task_bundle" "$OPENCOMMANDER_QT_WAYLAND_RUNTIME"
fi
task_machine=$(uname -m)
task_archive_name="OpenCommander-linux-$task_machine.tar.gz"
task_candidate="$task_check_dir/$task_archive_name"
(cd "$task_dist"; tar -czf "$task_candidate" opencommander)
if ! "$task_python" "$task_root/../release/linux/check-package.py" \
    "$task_candidate" --acceptance-from "$task_root/../docs" --require-source-manifest \
    --expect-commit "$task_expected_commit" > "$task_check_dir/audit.json"; then
    cat "$task_check_dir/audit.json" >&2
    exit 1
fi
cat "$task_check_dir/audit.json"

# Test the archive that users will extract. Keep an app-only screenshot
# whose digest can be checked against the report for this exact package.
task_extracted="$task_check_dir/extracted package"
mkdir "$task_extracted"
tar -xzf "$task_candidate" -C "$task_extracted"
task_qpa=${OPENCOMMANDER_SMOKE_QPA_PLATFORM:-offscreen}
set --
if [ "$task_profile" = legacy-arm64 ]; then
    set -- --smoke-webp
fi
QT_QPA_PLATFORM="$task_qpa" QT_DEBUG_PLUGINS="${QT_DEBUG_PLUGINS:-0}" \
    timeout -k 5s 90s "$task_extracted/opencommander/opencommander" \
    --smoke-test "$@" --smoke-report "$task_check_dir/smoke.json" --screenshot "$task_check_dir/app-window.png"
task_report_name="OpenCommander-linux-$task_machine.verification.json"
task_screenshot_name="OpenCommander-linux-$task_machine.app-window.png"
"$task_python" - "$task_check_dir" "$task_report_name" "$task_machine" "$task_qpa" "$task_screenshot_name" "$task_profile" <<'PY'
import hashlib
import json
from pathlib import Path
import sys

directory = Path(sys.argv[1])
audit = json.loads((directory / 'audit.json').read_text(encoding='utf-8'))
smoke = json.loads((directory / 'smoke.json').read_text(encoding='utf-8'))
checks = ('ok', 'image', 'download', 'gui_copy', 'localization', 'window_exposed', 'offline_handbook', 'drawcompare')
if (smoke.get('platform') != 'Linux' or smoke.get('qt_platform') != sys.argv[4]
        or any(smoke.get(key) is not True for key in checks)):
    raise SystemExit('Extracted package did not confirm the Linux smoke checks.')
if sys.argv[6] == 'legacy-arm64' and smoke.get('webp_preview') is not True:
    raise SystemExit('Extracted ARM64 compatibility package did not show the WebP preview.')
screenshot = (directory / 'app-window.png').read_bytes()
if not screenshot.startswith(b'\x89PNG\r\n\x1a\n'):
    raise SystemExit('Extracted package did not produce a PNG of its app window.')
report = {**audit, 'architecture': sys.argv[3], 'build_profile': sys.argv[6], 'extracted_package_smoke': smoke,
          'app_window_screenshot': {'file': sys.argv[5], 'sha256': hashlib.sha256(screenshot).hexdigest()}}
(directory / sys.argv[2]).write_text(json.dumps(report, indent=2) + '\n', encoding='utf-8')
PY
mv -f "$task_candidate" "$task_artifacts/$task_archive_name"
mv -f "$task_check_dir/$task_report_name" "$task_artifacts/$task_report_name"
mv -f "$task_check_dir/app-window.png" "$task_artifacts/$task_screenshot_name"
(cd "$task_artifacts"; sha256sum OpenCommander-linux-*.tar.gz > SHA256SUMS)
printf 'Linux application: %s\n' "$task_bundle/opencommander"
