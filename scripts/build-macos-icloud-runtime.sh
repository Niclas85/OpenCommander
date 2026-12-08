#!/bin/sh
# Build the isolated iCloud runtime from pinned upstream source. The app
# signing script signs the resulting helper with the app's Developer ID.
set -eu
test "$#" = 3 || { echo 'Usage: build-macos-icloud-runtime.sh source.tar.gz new-output-directory /absolute/go' >&2; exit 2; }
task_archive=$1
task_output=$2
task_go=$3
task_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
case "$task_archive" in /*) ;; *) exit 2 ;; esac
case "$task_output" in /*) ;; *) exit 2 ;; esac
case "$task_go" in /*) ;; *) exit 2 ;; esac
test -f "$task_archive"
test -x "$task_go"
test ! -e "$task_output"
test ! -L "$task_output"
task_sha=$(shasum -a 256 "$task_archive")
test "${task_sha%% *}" = 68afd7f68c84bd978966feae2116339aa7bf454b39c573910c462e87c3774d5a
export GOTOOLCHAIN=local GOENV=off GOWORK=off GOFLAGS= CGO_ENABLED=0 GOOS=darwin GOARCH=arm64
test "$("$task_go" version | cut -d ' ' -f 3)" = go1.27.4
task_parent=$(dirname -- "$task_output")
task_stage=$(mktemp -d "$task_parent/.icloud-runtime.XXXXXX")
trap 'rm -rf "$task_stage"' EXIT HUP INT TERM
mkdir "$task_stage/result"
tar -xzf "$task_archive" -C "$task_stage"
cd "$task_stage/rclone-1.75.2"
git apply --check "$task_root/ios/rclone-icloud-file-revision-v1.75.2.patch"
git apply "$task_root/ios/rclone-icloud-file-revision-v1.75.2.patch"
# This executable only handles iCloud and its local transfer endpoints. Other
# providers continue to use the normal rclone installation.
cat > opencommander_main.go <<'GO'
package main

import (
    _ "github.com/rclone/rclone/backend/iclouddrive"
    _ "github.com/rclone/rclone/backend/local"
    "github.com/rclone/rclone/cmd"
    _ "github.com/rclone/rclone/cmd/backend"
    _ "github.com/rclone/rclone/cmd/config"
    _ "github.com/rclone/rclone/cmd/copy"
    _ "github.com/rclone/rclone/cmd/copyto"
    _ "github.com/rclone/rclone/cmd/deletefile"
    _ "github.com/rclone/rclone/cmd/lsjson"
    _ "github.com/rclone/rclone/cmd/mkdir"
    _ "github.com/rclone/rclone/cmd/move"
    _ "github.com/rclone/rclone/cmd/moveto"
    _ "github.com/rclone/rclone/cmd/obscure"
    _ "github.com/rclone/rclone/cmd/rmdir"
    _ "github.com/rclone/rclone/cmd/version"
)

func main() { cmd.Main() }
GO
task_result=$task_stage/result
task_helper=$task_result/OpenCommanderICloudRclone
"$task_go" build -mod=readonly -trimpath -buildvcs=false -ldflags='-s -w -X github.com/rclone/rclone/fs.Version=v1.75.2-opencommander.2' -o "$task_helper" opencommander_main.go
"$task_go" list -mod=readonly -deps -f '{{if and .Module (not .Module.Main)}}{{.Module.Path}}{{"\t"}}{{.Module.Version}}{{"\t"}}{{.Module.Dir}}{{end}}' opencommander_main.go > "$task_stage/dependencies"
LC_ALL=C sort -u "$task_stage/dependencies" > "$task_stage/modules"
task_licenses=$task_result/OpenCommanderICloudRclone-Licenses
mkdir "$task_licenses"
cp COPYING "$task_licenses/rclone.txt"
task_goroot=$("$task_go" env GOROOT)
cp "$task_goroot/LICENSE" "$task_licenses/Go-LICENSE.txt"
cp "$task_goroot/PATENTS" "$task_licenses/Go-PATENTS.txt"
task_tab=$(printf '\t')
while IFS="$task_tab" read -r task_module task_version task_dir; do
    test -n "$task_module" || continue
    test -n "$task_version"
    test -d "$task_dir"
    task_notice_dir="$task_licenses/modules/$task_module@$task_version"
    mkdir -p "$task_notice_dir"
    for task_notice in "$task_dir"/LICENSE* "$task_dir"/COPYING* "$task_dir"/NOTICE* "$task_dir"/PATENTS*; do
        if test -f "$task_notice"; then cp "$task_notice" "$task_notice_dir/"; fi
    done
    if test -z "$(ls -A "$task_notice_dir")"; then
        echo "Dependency has no collected license notice: $task_module@$task_version" >&2
        exit 1
    fi
done < "$task_stage/modules"
"$task_helper" version | sed -n '1p' | /usr/bin/grep -Fx 'rclone v1.75.2-opencommander.2'
test ! -e "$task_output"
test ! -L "$task_output"
mv "$task_result" "$task_output"
echo "BUILT_ICLOUD_RUNTIME $task_output/OpenCommanderICloudRclone"
