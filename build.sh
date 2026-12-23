#!/usr/bin/env bash
#
# Builds build/MacRAMMap.app without an Xcode project.
#
#   ./build.sh               this Mac's architecture only (fast, for development)
#   ./build.sh --universal   Apple silicon + Intel (arm64 + x86_64, merged with lipo)
#
set -euo pipefail

usage() {
  sed -n '3,7p' "$0" | sed 's/^# \{0,1\}//'
}

UNIVERSAL=0
for arg in "$@"; do
  case "$arg" in
    --universal) UNIVERSAL=1 ;;
    -h|--help)   usage; exit 0 ;;
    *)           echo "Unknown option: $arg" >&2; usage >&2; exit 2 ;;
  esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

SRC="$SCRIPT_DIR/MacRAMMap"
SDK="$(xcrun --show-sdk-path --sdk macosx)"
APP="$SCRIPT_DIR/build/MacRAMMap.app"
OBJ_DIR="$SCRIPT_DIR/build/obj"
MODULE_CACHE="${TMPDIR:-/tmp}/macrammap-module-cache"
MIN_MACOS="14.0"

if [ "$UNIVERSAL" = 1 ]; then
  ARCHS=(arm64 x86_64)
else
  ARCHS=("$(uname -m)")
fi

rm -rf "$APP" "$OBJ_DIR"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$OBJ_DIR" "$MODULE_CACHE"

cp "$SRC/Info.plist" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleExecutable MacRAMMap" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier com.macrammap.app" "$APP/Contents/Info.plist"

# ── Localization ────────────────────────────────────────────────────────────
# InfoPlist.strings per language, and the String Catalog compiled into
# <lang>.lproj/Localizable.strings(dict).
for lproj in "$SRC"/Resources/*.lproj; do
  [ -d "$lproj" ] && cp -R "$lproj" "$APP/Contents/Resources/"
done
CATALOG="$SRC/Resources/Localizable.xcstrings"
if [ -f "$CATALOG" ]; then
  echo "▶ Compiling Localizable.xcstrings..."
  xcrun xcstringstool compile "$CATALOG" --output-directory "$APP/Contents/Resources" >/dev/null
fi

# ── App icon ────────────────────────────────────────────────────────────────
echo "▶ Building app icon..."
ICON_SRC="$SRC/Resources/AppIcon-1024.png"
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

# ── Rust core (libmacrammap_core.a) and the `macrammap` command ─────────────
if [ "$UNIVERSAL" = 1 ]; then
  MACOSX_DEPLOYMENT_TARGET="$MIN_MACOS" "$SCRIPT_DIR/rust/build.sh" --cli --universal
else
  MACOSX_DEPLOYMENT_TARGET="$MIN_MACOS" "$SCRIPT_DIR/rust/build.sh" --cli --arch "${ARCHS[0]}"
fi

# ── Compile, one architecture at a time ─────────────────────────────────────
SWIFT_SOURCES=(
  "$SRC/MacRAMMapApp.swift"
  "$SRC/ContentView.swift"
  "$SRC"/Models/*.swift
  "$SRC"/Core/*.swift
  "$SRC"/Utilities/*.swift
  "$SRC"/Views/*.swift
  "$SRC"/Views/Components/*.swift
)

BINARIES=()
for arch in "${ARCHS[@]}"; do
  ARCH_DIR="$OBJ_DIR/$arch"
  RUST_LIB="$SCRIPT_DIR/rust/target/macrammap/$arch/libmacrammap_core.a"
  mkdir -p "$ARCH_DIR"

  echo "▶ [$arch] Compiling MachHelpers.c..."
  clang -c -O2 -arch "$arch" -mmacosx-version-min="$MIN_MACOS" \
    -isysroot "$SDK" \
    -I "$SRC/MachHelpers/include" \
    "$SRC/MachHelpers/MachHelpers.c" \
    -o "$ARCH_DIR/MachHelpers.o"

  echo "▶ [$arch] Compiling Swift 6 sources..."
  TMPDIR="${TMPDIR:-/tmp}" swiftc -swift-version 6 \
    -O \
    -disable-sandbox \
    -target "$arch-apple-macosx$MIN_MACOS" \
    -sdk "$SDK" \
    -module-cache-path "$MODULE_CACHE" \
    -Xcc -fmodules-cache-path="$MODULE_CACHE" \
    -import-objc-header "$SRC/MacRAMMap-Bridging-Header.h" \
    -o "$ARCH_DIR/MacRAMMap" \
    "$ARCH_DIR/MachHelpers.o" \
    "$RUST_LIB" \
    -framework IOKit \
    "${SWIFT_SOURCES[@]}"

  BINARIES+=("$ARCH_DIR/MacRAMMap")
done

if [ "${#BINARIES[@]}" -gt 1 ]; then
  echo "▶ Merging ${ARCHS[*]} with lipo..."
  lipo -create "${BINARIES[@]}" -output "$APP/Contents/MacOS/MacRAMMap"
else
  cp "${BINARIES[0]}" "$APP/Contents/MacOS/MacRAMMap"
fi

# Signed by rust/build.sh; nested code must be signed before the app is.
mkdir -p "$APP/Contents/Helpers"
cp "$SCRIPT_DIR/rust/target/macrammap/macrammap" "$APP/Contents/Helpers/macrammap"

echo "▶ Signing MacRAMMap.app..."
codesign --force --sign - \
  --entitlements "$SRC/MacRAMMap.entitlements" \
  "$APP"

rm -rf "$OBJ_DIR"
echo "✅ Built: $APP ($(lipo -archs "$APP/Contents/MacOS/MacRAMMap"))"
