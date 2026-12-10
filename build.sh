#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

SDK="$(xcrun --show-sdk-path --sdk macosx)"
APP="$SCRIPT_DIR/build/MacRAMMap.app"
OBJ="$SCRIPT_DIR/build/MachHelpers.o"
MODULE_CACHE="${TMPDIR:-/tmp}/macrammap-module-cache"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$MODULE_CACHE"

cp "$SCRIPT_DIR/MacRAMMap/Info.plist" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleExecutable MacRAMMap" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier com.macrammap.app" "$APP/Contents/Info.plist"

# Vietnamese localization (system menus, standard buttons, bundle strings)
cp -R "$SCRIPT_DIR/MacRAMMap/Resources/vi.lproj" "$APP/Contents/Resources/"

echo "▶ Building app icon..."
ICON_SRC="$SCRIPT_DIR/MacRAMMap/Resources/AppIcon-1024.png"
if [ ! -f "$ICON_SRC" ]; then
  mkdir -p "$(dirname "$ICON_SRC")"
  swift "$SCRIPT_DIR/tools/make_icon.swift" "$ICON_SRC"
fi
ICONSET="$SCRIPT_DIR/build/AppIcon.iconset"
rm -rf "$ICONSET" && mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  sips -z $s $s "$ICON_SRC" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) "$ICON_SRC" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$ICONSET"
/usr/libexec/PlistBuddy -c "Delete :CFBundleIconFile" "$APP/Contents/Info.plist" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$APP/Contents/Info.plist"

echo "▶ Compiling MachHelpers.c..."
clang -c -O2 -mmacosx-version-min=14.0 \
  "$SCRIPT_DIR/MacRAMMap/MachHelpers.c" \
  -isysroot "$SDK" \
  -o "$OBJ"

echo "▶ Compiling Swift 6 sources..."
TMPDIR="${TMPDIR:-/tmp}" swiftc -swift-version 6 \
  -O \
  -disable-sandbox \
  -target arm64-apple-macosx14.0 \
  -sdk "$SDK" \
  -module-cache-path "$MODULE_CACHE" \
  -Xcc -fmodules-cache-path="$MODULE_CACHE" \
  -import-objc-header "$SCRIPT_DIR/MacRAMMap/MacRAMMap-Bridging-Header.h" \
  -o "$APP/Contents/MacOS/MacRAMMap" \
  "$OBJ" \
  "$SCRIPT_DIR/MacRAMMap/MacRAMMapApp.swift" \
  "$SCRIPT_DIR/MacRAMMap/ContentView.swift" \
  "$SCRIPT_DIR/MacRAMMap/Models/"*.swift \
  "$SCRIPT_DIR/MacRAMMap/Core/"*.swift \
  "$SCRIPT_DIR/MacRAMMap/Utilities/"*.swift \
  "$SCRIPT_DIR/MacRAMMap/Views/"*.swift \
  "$SCRIPT_DIR/MacRAMMap/Views/Components/"*.swift

echo "▶ Signing MacRAMMap.app..."
codesign --force --sign - \
  --entitlements "$SCRIPT_DIR/MacRAMMap/MacRAMMap.entitlements" \
  "$APP"

rm -f "$OBJ"
echo "✅ Built: $APP"
