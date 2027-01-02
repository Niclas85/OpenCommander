#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
swiftc ios/OpenCommander/DuplicateSearch.swift ios/tests/DuplicateSearchTests.swift -o "$work/duplicates"
"$work/duplicates"
