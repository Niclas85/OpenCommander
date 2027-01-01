#!/bin/sh
# Package only a fully validated, notarized app; never alter its signature.
set -eu
test "$#" = 2 || { echo 'Usage: package-macos-ntfs-release.sh /absolute/OpenCommander.app /new/output-directory' >&2; exit 2; }
task_app=$1
task_output=$2
task_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
case "$task_app" in /*/OpenCommander.app) ;; *) exit 2 ;; esac
case "$task_output" in /*) ;; *) exit 2 ;; esac
test ! -e "$task_output"
if [ -n "$(git -C "$task_root" status --porcelain)" ]; then
    echo 'Packaging requires a clean checkout. Use a separate git worktree at the commit used to build the app.' >&2
    exit 1
fi
python3 "$task_root/scripts/check-macos-ntfs-distribution.py" "$task_app"
if find "$task_app" \( -name '*.p8' -o -name '*.p12' -o -name '*-oauth.json' -o -name 'rclone.conf' -o -name 'AuthKey_*' \) -print | grep -q .; then
    echo 'Publisher/account configuration found; refusing public packaging.' >&2
    exit 1
fi
task_version=$(plutil -extract CFBundleShortVersionString raw -o - "$task_app/Contents/Info.plist")
task_release_tag=${OPENCOMMANDER_RELEASE_TAG:-$(date -u +%Y%m%d)}
task_readme=${OPENCOMMANDER_RELEASE_README:-}
if [ -z "$task_readme" ]; then
    task_readme=$(ls -1 "$task_root"/docs/releases/macos-ntfs-*.md 2>/dev/null | sort | tail -n 1)
fi
test -f "$task_readme"
mkdir -p "$task_output/Package"
ditto "$task_app" "$task_output/Package/OpenCommander.app"
cp "$task_readme" "$task_output/Package/README.md"
sh "$task_root/mcp/package.sh" "$task_output/Package/OpenCommander-MCP"
cp "$task_root/LICENSE" "$task_output/Package/LICENSE-OpenCommander.txt"
cp "$task_root/ntfs/NTFS3G/COPYING" "$task_output/Package/LICENSE-NTFS-GPL.txt"
cp "$task_root/ntfs/NTFS3G/THIRD-PARTY.md" "$task_output/Package/NTFS-THIRD-PARTY.md"
cp "$task_app/Contents/Resources/Zstandard-LICENSE.txt" "$task_output/Package/LICENSE-Zstandard.txt"
task_zip_license=${OPENCOMMANDER_ZIPFOUNDATION_LICENSE:-$task_root/ntfs/NTFS3G/.build-native/experimental-app/SourcePackages/checkouts/ZIPFoundation/LICENSE}
if [ ! -f "$task_zip_license" ]; then
    task_zip_license=$(find "$task_root/ntfs/NTFS3G/.build-native" "$HOME/Library/Developer/Xcode/DerivedData" -maxdepth 7 -path '*ZIPFoundation*/LICENSE' -print -quit 2>/dev/null || true)
fi
test -f "$task_zip_license"
cp "$task_zip_license" "$task_output/Package/LICENSE-ZIPFoundation.txt"
git -C "$task_root" rev-parse HEAD > "$task_output/Package/SOURCE-COMMIT.txt"
task_commit=$(git -C "$task_root" rev-parse --short=7 HEAD)
task_archive="OpenCommander-${task_version}-macos-arm64-ntfs-${task_release_tag}.zip"
task_source_archive="OpenCommander-${task_commit}-ntfs-source.zip"
git -C "$task_root" archive --format=zip --prefix=OpenCommander-source/ --output="$task_output/$task_source_archive" HEAD
ditto -c -k --sequesterRsrc --keepParent "$task_output/Package" "$task_output/$task_archive"
(cd "$task_output" && shasum -a 256 "$task_archive" "$task_source_archive" > "SHA256SUMS-NTFS-${task_release_tag}.txt")
echo 'PASS full notarized NTFS package, corresponding source and checksums created'
