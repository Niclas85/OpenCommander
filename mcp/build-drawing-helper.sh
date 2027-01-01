#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
xcrun --sdk macosx swiftc -target arm64-apple-macos13 -O ios/OpenCommander/DrawingComparison.swift ios/OpenCommander/DrawingDXF.swift ios/OpenCommander/DrawingMotion.swift ios/OpenCommanderMacBridge/DrawingSVG.swift mcp/DrawingHelper/main.swift -o "$1"
