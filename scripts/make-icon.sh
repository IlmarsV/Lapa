#!/bin/bash
# Redraws Lapa.icns from scripts/make-icon.swift. Only needed when the icon design changes;
# the built file is checked in, so build.sh does not depend on this.
set -euo pipefail
cd "$(dirname "$0")/.."
TMP="$(mktemp -d)"
SDK=""
for candidate in $(ls -d /Library/Developer/CommandLineTools/SDKs/MacOSX[0-9]*.[0-9]*.sdk 2>/dev/null | sort -V -r); do
    if echo 'import AppKit' | swiftc -sdk "$candidate" -typecheck - >/dev/null 2>&1; then SDK="$candidate"; break; fi
done
[ -n "$SDK" ] || { echo "No macOS SDK matches the installed Swift compiler."; exit 1; }
swiftc -O -swift-version 5 -sdk "$SDK" -o "$TMP/make-icon" scripts/make-icon.swift
"$TMP/make-icon" "$TMP/Lapa.iconset" "${1:-$TMP/mark.png}"
iconutil -c icns "$TMP/Lapa.iconset" -o Lapa.icns
[ -n "${KEEP_ICONSET:-}" ] && cp -R "$TMP/Lapa.iconset" "$KEEP_ICONSET"
rm -rf "$TMP"
echo "Wrote $PWD/Lapa.icns"
