#!/usr/bin/env bash
#
# Finds every localizable string in the Swift sources (the compiler's own
# extraction, as Xcode does for String Catalogs) and merges them into
# MacRAMMap/Resources/Localizable.xcstrings. Run after changing UI text,
# then add the English for the strings it lists.
#
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC="$ROOT/MacRAMMap"
OUT="${TMPDIR:-/tmp}/macrammap-strings"
SDK="$(xcrun --show-sdk-path --sdk macosx)"
MODULE_CACHE="${TMPDIR:-/tmp}/macrammap-module-cache"
rm -rf "$OUT" && mkdir -p "$OUT"

xcrun swiftc -swift-version 6 -parse-as-library -c -wmo \
  -target "$(uname -m)-apple-macosx14.0" -sdk "$SDK" \
  -module-name MacRAMMap \
  -module-cache-path "$MODULE_CACHE" -Xcc -fmodules-cache-path="$MODULE_CACHE" \
  -import-objc-header "$SRC/MacRAMMap-Bridging-Header.h" \
  -emit-localized-strings -emit-localized-strings-path "$OUT" \
  -o "$OUT/MacRAMMap.o" \
  "$SRC/MacRAMMapApp.swift" "$SRC/ContentView.swift" \
  "$SRC"/Models/*.swift "$SRC"/Core/*.swift "$SRC"/Utilities/*.swift \
  "$SRC"/Views/*.swift "$SRC"/Views/Components/*.swift

python3 "$ROOT/tools/sync_strings.py" "$SRC/Resources/Localizable.xcstrings" "$OUT"
