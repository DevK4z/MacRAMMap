#!/usr/bin/env bash
#
# Points Casks/macrammap.rb at a version and its checksum.
#
#   ./tools/update_cask.sh 1.3.0                             checksum from the GitHub release
#   ./tools/update_cask.sh 1.3.0 build/release/SHA256SUMS.txt
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="${1:?usage: update_cask.sh <version> [SHA256SUMS.txt]}"
CASK="$ROOT/Casks/macrammap.rb"

if [ -n "${2:-}" ]; then
  SUMS="$(cat "$2")"
else
  SUMS="$(curl -fsSL "https://github.com/DevK4z/MacRAMMap/releases/download/v$VERSION/SHA256SUMS.txt")"
fi
SHA="$(awk -v name="MacRAMMap-$VERSION-universal.dmg" '$2 == name { print $1 }' <<<"$SUMS")"
[[ "$SHA" =~ ^[0-9a-f]{64}$ ]] || { echo "No checksum for MacRAMMap-$VERSION-universal.dmg" >&2; exit 1; }

sed -i '' -E \
  -e "s/^  version .*/  version \"$VERSION\"/" \
  -e "s/^  sha256 .*/  sha256 \"$SHA\"/" "$CASK"
echo "✅ $CASK → $VERSION ($SHA)"
