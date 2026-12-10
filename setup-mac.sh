#!/bin/zsh
# Local setup for Bon on macOS (Apple Silicon).
# Usage: ./setup-mac.sh, then start Bon with ./bon
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT"

# Pinned release (tools/tool-lock.json runtime.release) and the SHA-256 published by GitHub.
RUNTIME_RELEASE="prism-b10709-9a9394a"
RUNTIME_ASSET="llama-prism-b10709-9a9394a-bin-macos-arm64.tar.gz"
RUNTIME_URL="https://github.com/PrismML-Eng/llama.cpp/releases/download/${RUNTIME_RELEASE}/${RUNTIME_ASSET}"
RUNTIME_SHA256="f9cdf245fb7b832f1996dd776b321d4ae1f23b6d88c380100f636742c3a980ff"
HF_HUB_VERSION="1.32.0"

DOWNLOADS="$ROOT/tools/.downloads"
RUNTIME_DIR="$ROOT/tools/prism-macos"
mkdir -p "$DOWNLOADS" "$RUNTIME_DIR"

echo "[1/4] Python 3.12 virtual environment (.venv)"
PY="$(command -v python3.12 || true)"
[ -n "$PY" ] || { echo "[ERROR] python3.12 not found."; exit 1; }
if [ ! -x "$ROOT/.venv/bin/python" ]; then
  "$PY" -m venv "$ROOT/.venv"
fi
"$ROOT/.venv/bin/python" -B -m pip install --quiet --disable-pip-version-check "huggingface_hub==${HF_HUB_VERSION}"
"$ROOT/.venv/bin/python" -B -c "import huggingface_hub,sys; print('huggingface_hub', huggingface_hub.__version__)"

echo "[2/4] Download llama.cpp (Prism, macOS arm64) and verify SHA-256"
ARCHIVE="$DOWNLOADS/$RUNTIME_ASSET"
if [ ! -f "$ARCHIVE" ] || ! echo "$RUNTIME_SHA256  $ARCHIVE" | shasum -a 256 -c --status; then
  curl -fL --retry 3 -o "$ARCHIVE.partial" "$RUNTIME_URL"
  mv "$ARCHIVE.partial" "$ARCHIVE"
fi
echo "$RUNTIME_SHA256  $ARCHIVE" | shasum -a 256 -c -
rm -rf "$RUNTIME_DIR"/*
tar -xzf "$ARCHIVE" -C "$RUNTIME_DIR" --strip-components=1

echo "[3/4] Check server version"
VERSION_OUT="$("$RUNTIME_DIR/llama-server" --version 2>&1 || true)"
echo "$VERSION_OUT" | grep -q "build 10709, commit 9a9394a89" || { echo "[ERROR] Unexpected version: $VERSION_OUT"; exit 1; }
echo "$VERSION_OUT" | head -2

echo "[4/4] Download and verify the default model (bon2.5:27b-5gb, ~5.6 GiB)"
"$ROOT/.venv/bin/python" -B "$ROOT/scripts/bon.py" pull bon2.5:27b-5gb

echo ""
echo "Setup complete. Start Bon with: $ROOT/bon"
