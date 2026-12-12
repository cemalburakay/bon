#!/bin/sh
# Bon setup for macOS (Apple Silicon and Intel). Self-contained: it needs only what ships with macOS
# (sh, curl, tar, shasum, plutil). Everything else is downloaded, SHA-256 verified and kept inside
# this repository folder: the Python interpreter, the Python packages, the llama.cpp runtime and the model.
#
# Usage:  ./setup-repo-mac.sh [--skip-model] [--help]     then start Bon with ./bon
set -eu

SKIP_MODEL=0
for arg in "$@"; do
  case "$arg" in
    --skip-model) SKIP_MODEL=1 ;;
    -h|--help) sed -n '2,7p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "[ERROR] Unknown option: $arg" >&2; exit 2 ;;
  esac
done

ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT"
LOCK="$ROOT/tools/tool-lock.json"
die() { echo "[ERROR] $*" >&2; exit 1; }

[ "$(uname -s)" = "Darwin" ] || die "setup-repo-mac.sh is for macOS. On Windows run setup-repo-win.cmd."
[ -f "$LOCK" ] || die "Missing $LOCK. Run this script from a complete clone of the repository."
for tool in curl tar shasum plutil df; do
  command -v "$tool" >/dev/null 2>&1 || die "Required macOS tool not found: $tool"
done

# Isolate the whole setup from the user's Python/pip configuration.
export PYTHONDONTWRITEBYTECODE=1 PYTHONNOUSERSITE=1 PYTHONUTF8=1 PIP_CONFIG_FILE=/dev/null
export PIP_DISABLE_PIP_VERSION_CHECK=1 PIP_NO_INPUT=1
unset PYTHONHOME PYTHONPATH VIRTUAL_ENV

# Architecture (Rosetta-aware: a translated shell still reports x86_64).
if [ "$(sysctl -n hw.optional.arm64 2>/dev/null || echo 0)" = "1" ]; then ARCH=arm64; else ARCH=x64; fi
echo "Platform: macOS $(sw_vers -productVersion 2>/dev/null || echo '?') ($ARCH)"

lock() { plutil -extract "$1" raw -o - "$LOCK" 2>/dev/null || die "tool-lock.json is missing key: $1"; }
sha256_ok() { [ -f "$1" ] && [ "$(shasum -a 256 "$1" | awk '{print $1}')" = "$2" ]; }
download() { # url dest sha256
  if sha256_ok "$2" "$3"; then echo "  cached: $(basename "$2")"; return 0; fi
  echo "  downloading: $(basename "$2")"
  curl -fL --retry 3 --retry-delay 2 --connect-timeout 30 -o "$2.partial" "$1" || die "Download failed: $1"
  mv "$2.partial" "$2"
  sha256_ok "$2" "$3" || { rm -f "$2"; die "SHA-256 mismatch for $(basename "$2"); the file was deleted."; }
}

DL="$ROOT/tools/$(lock layout.download_dir)"
PY_DIR="$ROOT/tools/$(lock layout.macos_python_dir)"
RT_DIR="$ROOT/tools/$(lock layout.macos_runtime_dir)"
MODEL_DIR="$ROOT/$(lock layout.model_dir)"
PY_VERSION="$(lock macos.python.version)"
mkdir -p "$DL" "$MODEL_DIR"

FREE_KB="$(df -k "$ROOT" | awk 'NR==2{print $4}')"
MIN_GIB="$(lock macos.min_free_gib)"
[ "$FREE_KB" -ge $((MIN_GIB * 1024 * 1024)) ] 2>/dev/null || echo "[WARN] Less than $MIN_GIB GiB free in this folder; the model download may fail."

echo "Terms: Bon is MIT-licensed; downloaded components keep their own licenses (see THIRD-PARTY-NOTICES.md)."
echo "Python (PSF), llama.cpp (MIT, PrismML build) and the Bonsai model (Apache-2.0) are fetched unattended."

echo "[1/5] Portable Python $PY_VERSION"
if [ "$("$PY_DIR/bin/python3" --version 2>/dev/null || true)" != "Python $PY_VERSION" ]; then
  PY_URL="$(lock macos.python.archives.$ARCH.url)"
  PY_ARCHIVE="$DL/$(basename "$PY_URL" | sed 's/%2B/+/')"
  download "$PY_URL" "$PY_ARCHIVE" "$(lock macos.python.archives.$ARCH.sha256)"
  rm -rf "$PY_DIR"; mkdir -p "$PY_DIR"
  tar -xzf "$PY_ARCHIVE" -C "$PY_DIR" --strip-components=1
fi
PYBIN="$PY_DIR/bin/python3"
[ "$("$PYBIN" --version 2>&1)" = "Python $PY_VERSION" ] || die "Unexpected Python version: $("$PYBIN" --version 2>&1)"
echo "  $("$PYBIN" --version) at $PY_DIR"

echo "[2/5] Hash-pinned Python packages"
REQ="$ROOT/$(lock macos.requirements.$ARCH)"
[ -f "$REQ" ] || die "Missing requirements file: $REQ"
"$PYBIN" -I -m pip install --quiet --require-hashes --no-deps --only-binary=:all: --no-warn-script-location -r "$REQ" \
  || die "Package installation failed (hashes are enforced; check the network and retry)."
CERT_FILE="$("$PYBIN" -I -m certifi)"
export SSL_CERT_FILE="$CERT_FILE"
"$PYBIN" -I -c "import huggingface_hub; print('  huggingface_hub', huggingface_hub.__version__)" || die "huggingface_hub could not be imported."

echo "[3/5] Prism llama.cpp runtime ($ARCH)"
SERVER="$RT_DIR/$(lock macos.runtime.server_executable)"
WANT_VERSION="$(lock runtime.version_contains)"
if ! "$SERVER" --version 2>&1 | grep -q "$WANT_VERSION"; then
  RT_FILE="$(lock macos.runtime.archives.$ARCH.filename)"
  RT_ARCHIVE="$DL/$RT_FILE"
  download "https://github.com/$(lock runtime.repository)/releases/download/$(lock runtime.release)/$RT_FILE" "$RT_ARCHIVE" "$(lock macos.runtime.archives.$ARCH.sha256)"
  rm -rf "$RT_DIR"; mkdir -p "$RT_DIR"
  tar -xzf "$RT_ARCHIVE" -C "$RT_DIR" --strip-components=1
  xattr -dr com.apple.quarantine "$RT_DIR" "$PY_DIR" 2>/dev/null || true
fi
VERSION_OUT="$(DYLD_LIBRARY_PATH="$RT_DIR" "$SERVER" --version 2>&1 || true)"
echo "$VERSION_OUT" | grep -q "$WANT_VERSION" || die "Unexpected llama-server version: $VERSION_OUT"
echo "  $(echo "$VERSION_OUT" | head -1)"

echo "[4/5] Application self-check"
DEFAULT_TAG="$(lock models.default_macos)"
CONFIGURED="$("$PYBIN" -I -c "import runpy,sys; print(runpy.run_path(sys.argv[1])['DEFAULT_MODEL_TAG'])" "$ROOT/scripts/bon.py")" || die "scripts/bon.py failed to load."
[ "$CONFIGURED" = "$DEFAULT_TAG" ] || die "Default model mismatch: app '$CONFIGURED' vs lock '$DEFAULT_TAG'."
echo "  default model: $DEFAULT_TAG"

echo "[5/5] Default model"
if [ "$SKIP_MODEL" = "1" ]; then
  echo "  skipped (--skip-model); run: ./bon pull $DEFAULT_TAG"
else
  "$PYBIN" -I -B "$ROOT/scripts/bon.py" pull "$DEFAULT_TAG" || die "Model download/verification failed; rerun this script to resume."
fi

find "$PY_DIR" -type d -name __pycache__ -prune -exec rm -rf {} + 2>/dev/null || true
chmod +x "$ROOT/bon" 2>/dev/null || true
echo ""
echo "Setup complete. Start Bon with: $ROOT/bon"
echo "Other models are not pulled automatically: ./bon --help lists tags, then ./bon pull <tag>."
