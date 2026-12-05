#!/bin/bash
# Builds Lapa.app next to this script. Needs only the Swift command line tools
# (it calls swiftc directly, so neither Xcode nor SwiftPM is required).
set -euo pipefail
cd "$(dirname "$0")"
APP="Lapa.app"
NEW="Lapa.build.app"     # built on the side, so a failed build never removes the working app
rm -rf "$NEW"
mkdir -p "$NEW/Contents/MacOS"
# The newest SDK can be ahead of the installed compiler, so use the newest one that compiles.
SDK=""
for candidate in $(ls -d /Library/Developer/CommandLineTools/SDKs/MacOSX[0-9]*.[0-9]*.sdk 2>/dev/null | sort -V -r); do
    if echo 'import AppKit' | swiftc -sdk "$candidate" -typecheck - >/dev/null 2>&1; then SDK="$candidate"; break; fi
done
# Where there are no command line tools SDKs (a machine with only Xcode), use the one Xcode points at.
if [ -z "$SDK" ]; then
    candidate="$(xcrun --sdk macosx --show-sdk-path 2>/dev/null || true)"
    if [ -n "$candidate" ] && echo 'import AppKit' | swiftc -sdk "$candidate" -typecheck - >/dev/null 2>&1; then SDK="$candidate"; fi
fi
[ -n "$SDK" ] || { echo "No macOS SDK matches the installed Swift compiler."; exit 1; }
swiftc -O -swift-version 5 -sdk "$SDK" -target arm64-apple-macos13.0 \
    -module-name Lapa -o "$NEW/Contents/MacOS/Lapa" Sources/*.swift
cp Info.plist "$NEW/Contents/Info.plist"
mkdir -p "$NEW/Contents/Resources"
cp Lapa.icns "$NEW/Contents/Resources/Lapa.icns"
codesign --force --sign - "$NEW" >/dev/null 2>&1 || true
rm -rf "$APP"
mv "$NEW" "$APP"
echo "Built $PWD/$APP"
