#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
swiftc -O ios/OpenCommander/DrawingComparison.swift ios/OpenCommander/DrawingDXF.swift ios/OpenCommander/DrawingMotion.swift ios/OpenCommanderMacBridge/DrawingSVG.swift ios/tests/DrawingComparisonTests/main.swift -o "$work/check"
"$work/check" "$work"
