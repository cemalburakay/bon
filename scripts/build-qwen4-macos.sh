#!/bin/sh
# Builds the separate llama-server that bon3:35b needs (Apple Silicon only).
# Pinned PrismML llama.cpp source + the patches in patches/ + pinned official CMake.
# Everything stays under tools/. The binary used by the other model tags is not touched.
# Needs the Xcode Command Line Tools. Usage: sh scripts/build-qwen4-macos.sh
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LOCK="$ROOT/tools/tool-lock.json"
die() { echo "[ERROR] $*" >&2; exit 1; }
[ "$(uname -s)" = "Darwin" ] || die "This script is for macOS."
[ "$(sysctl -n hw.optional.arm64 2>/dev/null || echo 0)" = "1" ] || die "bon3:35b needs Apple Silicon."
xcode-select -p >/dev/null 2>&1 || die "Install the Command Line Tools first: xcode-select --install"
lock() { plutil -extract "macos.qwen4_build.$1" raw -o - "$LOCK" 2>/dev/null || die "tool-lock.json is missing key: $1"; }

REPO="$(lock repository)"; TAG="$(lock tag)"; COMMIT="$(lock commit)"
PATCHES="$ROOT/$(lock patch_dir)"
DEST="$ROOT/tools/$(lock output_dir)"
CM_URL="$(lock cmake.url)"; CM_SHA="$(lock cmake.sha256)"
WORK="$ROOT/tools/.downloads/qwen4"
STAMP="$COMMIT $(cat "$PATCHES"/*.patch | shasum -a 256 | awk '{print $1}')"
if [ -x "$DEST/llama-server" ] && [ "$(cat "$DEST/.bon-installed" 2>/dev/null || true)" = "$STAMP" ]; then
  echo "Already built: $DEST/llama-server"; exit 0
fi

mkdir -p "$WORK"
ARCHIVE="$WORK/$(basename "$CM_URL")"
sha256_ok() { [ -f "$1" ] && [ "$(shasum -a 256 "$1" | awk '{print $1}')" = "$2" ]; }
if ! sha256_ok "$ARCHIVE" "$CM_SHA"; then
  curl -fL --retry 3 -o "$ARCHIVE" "$CM_URL" || die "CMake download failed."
  sha256_ok "$ARCHIVE" "$CM_SHA" || { rm -f "$ARCHIVE"; die "CMake SHA-256 mismatch."; }
fi
rm -rf "$WORK/cmake" "$WORK/src" "$WORK/build"
mkdir -p "$WORK/cmake"
tar -xzf "$ARCHIVE" -C "$WORK/cmake" --strip-components=1
CMAKE="$WORK/cmake/CMake.app/Contents/bin/cmake"

git clone --quiet --depth 1 --branch "$TAG" "$REPO" "$WORK/src"
[ "$(git -C "$WORK/src" rev-parse HEAD)" = "$COMMIT" ] || die "Unexpected llama.cpp commit."
git -C "$WORK/src" apply "$PATCHES"/*.patch

"$CMAKE" -S "$WORK/src" -B "$WORK/build" -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF \
  -DGGML_METAL=ON -DGGML_METAL_EMBED_LIBRARY=ON -DLLAMA_BUILD_UI=OFF -DLLAMA_USE_PREBUILT_UI=OFF \
  -DLLAMA_OPENSSL=OFF -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_EXAMPLES=OFF
"$CMAKE" --build "$WORK/build" --target llama-server -j "$(sysctl -n hw.ncpu)"

rm -rf "$DEST"; mkdir -p "$DEST"
cp "$WORK/build/bin/llama-server" "$WORK/src/LICENSE" "$DEST/"
printf '%s\n' "$STAMP" > "$DEST/.bon-installed"
rm -rf "$WORK/src" "$WORK/build" "$WORK/cmake"
echo "Built: $DEST/llama-server"
