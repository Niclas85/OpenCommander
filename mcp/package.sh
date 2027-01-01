#!/bin/sh
set -eu
cd "$(dirname "$0")"
case "${1:-}" in /*) ;; *) exit 2 ;; esac
mkdir "$1"
for item in server.mjs compare.mjs storage.mjs session.mjs package.json package-lock.json config.example.json README.md install-macos.sh; do
    cp "$item" "$1/"
done
