#!/usr/bin/env bash
#
# Packages build/MacRAMMap.app for a release, into build/release/:
#
#   MacRAMMap-<version>-universal.dmg       with a shortcut to /Applications
#   MacRAMMap-<version>-universal.zip
#   macrammap-cli-<version>-universal.zip   the command-line tool alone
#   SHA256SUMS.txt
#
#   ./build.sh --universal && ./tools/package.sh
#
# The app's update checker looks for the .dmg and .zip by these names.
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="$ROOT/build/MacRAMMap.app"
CLI="$APP/Contents/Helpers/macrammap"
OUT="$ROOT/build/release"

[ -d "$APP" ] || { echo "Missing $APP: run ./build.sh --universal first" >&2; exit 1; }
for binary in "$APP/Contents/MacOS/MacRAMMap" "$CLI"; do
  archs=" $(lipo -archs "$binary") "
  [[ "$archs" == *" arm64 "* && "$archs" == *" x86_64 "* ]] || { echo "Not universal: $binary" >&2; exit 1; }
done
codesign --verify --deep --strict "$APP"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist")"
NAME="MacRAMMap-$VERSION-universal"
CLI_NAME="macrammap-cli-$VERSION-universal"

rm -rf "$OUT"
mkdir -p "$OUT"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT

echo "▶ $NAME.zip"
ditto -c -k --keepParent "$APP" "$OUT/$NAME.zip"

echo "▶ $CLI_NAME.zip"
ditto -c -k "$CLI" "$OUT/$CLI_NAME.zip"

echo "▶ $NAME.dmg"
mkdir "$STAGE/dmg"
ditto "$APP" "$STAGE/dmg/MacRAMMap.app"
ln -s /Applications "$STAGE/dmg/Applications"
# hdiutil now and then fails with "Resource busy" on CI machines: try again.
for attempt in 1 2 3; do
  if hdiutil create -quiet -volname "MacRAMMap $VERSION" -srcfolder "$STAGE/dmg" \
      -fs HFS+ -format UDZO -ov "$OUT/$NAME.dmg"; then break; fi
  [ "$attempt" -lt 3 ] || { echo "hdiutil failed" >&2; exit 1; }
  sleep 5
done
hdiutil verify -quiet "$OUT/$NAME.dmg"

(cd "$OUT" && shasum -a 256 -- *.dmg *.zip > SHA256SUMS.txt && cat SHA256SUMS.txt)
echo "✅ Packages: $OUT"
