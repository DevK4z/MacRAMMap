#!/usr/bin/env bash
#
# Builds the Rust performance core (libmacrammap_core.a) for MacRAMMap.
#
#   ./rust/build.sh               native architecture (fast, for development & swift test)
#   ./rust/build.sh --universal   arm64 + x86_64 fat static library (merged with lipo)
#   ./rust/build.sh --arch arm64  specific macOS architecture (arm64 or x86_64)
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MANIFEST="$SCRIPT_DIR/macrammap_core/Cargo.toml"
OUT_ROOT="$SCRIPT_DIR/target/macrammap"

MODE="native"
SINGLE_ARCH=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --universal) MODE="universal"; shift ;;
    --arch)      MODE="arch"; SINGLE_ARCH="${2:?missing arch}"; shift 2 ;;
    -h|--help)   sed -n '3,7p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *)           echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done

export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-14.0}"

rust_triple_for() {
  case "$1" in
    arm64|aarch64) echo "aarch64-apple-darwin" ;;
    x86_64)        echo "x86_64-apple-darwin" ;;
    *)             echo "Unsupported macOS arch: $1" >&2; exit 2 ;;
  esac
}

build_one() {
  local mac_arch="$1"
  local triple
  triple="$(rust_triple_for "$mac_arch")"
  local host_arch
  host_arch="$(uname -m)"

  if [ "$mac_arch" = "$host_arch" ] && [ "$MODE" != "universal" ]; then
    cargo build --release --manifest-path "$MANIFEST"
    local built="$SCRIPT_DIR/macrammap_core/target/release/libmacrammap_core.a"
  else
    cargo build --release --manifest-path "$MANIFEST" --target "$triple"
    local built="$SCRIPT_DIR/macrammap_core/target/$triple/release/libmacrammap_core.a"
  fi

  mkdir -p "$OUT_ROOT/$mac_arch"
  cp "$built" "$OUT_ROOT/$mac_arch/libmacrammap_core.a"
}

mkdir -p "$OUT_ROOT"

case "$MODE" in
  native)
    HOST_ARCH="$(uname -m)"
    echo "▶ [$HOST_ARCH] Building Rust core (libmacrammap_core.a)..."
    build_one "$HOST_ARCH"
    cp "$OUT_ROOT/$HOST_ARCH/libmacrammap_core.a" "$OUT_ROOT/libmacrammap_core.a"
    ;;
  arch)
    echo "▶ [$SINGLE_ARCH] Building Rust core (libmacrammap_core.a)..."
    build_one "$SINGLE_ARCH"
    cp "$OUT_ROOT/$SINGLE_ARCH/libmacrammap_core.a" "$OUT_ROOT/libmacrammap_core.a"
    ;;
  universal)
    echo "▶ [arm64] Building Rust core..."
    build_one arm64
    echo "▶ [x86_64] Building Rust core..."
    build_one x86_64
    echo "▶ Merging Rust static libraries with lipo..."
    lipo -create \
      "$OUT_ROOT/arm64/libmacrammap_core.a" \
      "$OUT_ROOT/x86_64/libmacrammap_core.a" \
      -output "$OUT_ROOT/libmacrammap_core.a"
    ;;
esac

echo "✅ Rust core ready: $OUT_ROOT/libmacrammap_core.a ($(lipo -archs "$OUT_ROOT/libmacrammap_core.a"))"
