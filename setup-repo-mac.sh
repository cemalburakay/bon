#!/bin/sh
# Bon setup for macOS (Apple Silicon and Intel). Self-contained: it needs only what ships with macOS
# (sh, curl, tar, shasum, plutil). Everything else is downloaded, SHA-256 verified and kept inside
# this repository folder: the Python interpreter, the Python packages, the llama.cpp runtime and the model.
#
# Running it again is always safe: every step first checks what is already in place and only changes
# what differs from tools/tool-lock.json. It updates the clone, then the tools, then the model.
#
# Usage:  ./setup-repo-mac.sh [--skip-update] [--skip-model] [--help]     then start Bon with ./bon
set -eu

SKIP_MODEL=0
SKIP_UPDATE=0
for arg in "$@"; do
  case "$arg" in
    --skip-model) SKIP_MODEL=1 ;;
    --skip-update) SKIP_UPDATE=1 ;;
    -h|--help) sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "[ERROR] Unknown option: $arg" >&2; exit 2 ;;
  esac
done

ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT"
LOCK="$ROOT/tools/tool-lock.json"
die() { echo "[ERROR] $*" >&2; exit 1; }

[ "$(uname -s)" = "Darwin" ] || die "setup-repo-mac.sh is for macOS. On Windows run setup-repo-win.cmd."

# Fast-forward the clone to its upstream branch. Never discards local work: any doubt means "skip".
# The function is parsed completely before it runs, so replacing this file during the pull is safe.
self_update() {
  [ "$SKIP_UPDATE" = "0" ] || return 0
  # /usr/bin/git is only a stub that opens an install dialog until the command line tools are installed.
  if ! xcode-select -p >/dev/null 2>&1 || ! command -v git >/dev/null 2>&1 || [ ! -e "$ROOT/.git" ]; then
    echo "  not a git clone (or git is not installed); using the files as they are"; return 0
  fi
  export GIT_TERMINAL_PROMPT=0
  before="$(git -C "$ROOT" rev-parse HEAD 2>/dev/null)" || { echo "  skipped (the clone has no commits)"; return 0; }
  git -C "$ROOT" rev-parse --abbrev-ref --symbolic-full-name '@{u}' >/dev/null 2>&1 || { echo "  skipped (the current branch has no upstream branch)"; return 0; }
  if [ -n "$(git -C "$ROOT" status --porcelain --untracked-files=no 2>/dev/null)" ]; then
    echo "[WARN] Update skipped: the clone has local changes. Commit or revert them and rerun setup to update."; return 0
  fi
  git -C "$ROOT" fetch --quiet 2>/dev/null || { echo "[WARN] Update skipped: could not reach the remote repository."; return 0; }
  git -C "$ROOT" merge --ff-only --quiet '@{u}' >/dev/null 2>&1 || { echo "[WARN] Update skipped: the local branch has diverged from its upstream."; return 0; }
  after="$(git -C "$ROOT" rev-parse HEAD)"
  if [ "$before" != "$after" ]; then
    echo "  pulled new commits; restarting with the updated setup script"
    exec /bin/sh "$ROOT/setup-repo-mac.sh" --skip-update "$@"
  fi
  echo "  the clone is already up to date"
}
echo "[1/6] Update"
self_update "$@"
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
  sha256_ok "$2.partial" "$3" || { rm -f "$2.partial"; die "SHA-256 mismatch for $(basename "$2"); the download was deleted."; }
  mv -f "$2.partial" "$2"
}
# A marker is written only after an archive was extracted completely, so an interrupted or outdated
# extraction is detected and repeated.
installed() { [ -f "$1/.bon-installed" ] && [ "$(cat "$1/.bon-installed")" = "$2" ]; }
extract() { # archive dir sha256: extract next to the target, then swap it in
  rm -rf "$2.new"; mkdir -p "$2.new"
  tar -xzf "$1" -C "$2.new" --strip-components=1 || { rm -rf "$2.new"; die "Could not extract $(basename "$1")."; }
  xattr -dr com.apple.quarantine "$2.new" 2>/dev/null || true
  printf '%s\n' "$3" > "$2.new/.bon-installed"
  rm -rf "$2"; mv "$2.new" "$2"
}

DL="$ROOT/tools/$(lock layout.download_dir)"
PY_DIR="$ROOT/tools/$(lock layout.macos_python_dir)"
RT_DIR="$ROOT/tools/$(lock layout.macos_runtime_dir)"
MODEL_DIR="$ROOT/$(lock layout.model_dir)"
PY_VERSION="$(lock macos.python.version)"
mkdir -p "$DL" "$MODEL_DIR"

FREE_KB="$(df -k "$ROOT" | awk 'NR==2{print $4}')"
MIN_GIB="$(lock macos.min_free_gib)"
DEFAULT_TAG="$(lock models.default)"

echo "Terms: Bon is MIT-licensed; downloaded components keep their own licenses (see THIRD-PARTY-NOTICES.md)."
echo "Python (PSF), llama.cpp (MIT, PrismML build) and the Bonsai model (Apache-2.0) are fetched unattended."

echo "[2/6] Portable Python $PY_VERSION"
PY_URL="$(lock macos.python.archives.$ARCH.url)"
PY_SHA="$(lock macos.python.archives.$ARCH.sha256)"
PY_ARCHIVE="$DL/$(basename "$PY_URL" | sed 's/%2B/+/')"
if ! installed "$PY_DIR" "$PY_SHA" || [ "$("$PY_DIR/bin/python3" --version 2>/dev/null || true)" != "Python $PY_VERSION" ]; then
  download "$PY_URL" "$PY_ARCHIVE" "$PY_SHA"
  extract "$PY_ARCHIVE" "$PY_DIR" "$PY_SHA"
else
  echo "  already installed"
fi
PYBIN="$PY_DIR/bin/python3"
[ "$("$PYBIN" --version 2>&1)" = "Python $PY_VERSION" ] || die "Unexpected Python version: $("$PYBIN" --version 2>&1)"
echo "  $("$PYBIN" --version) at $PY_DIR"

echo "[3/6] Hash-pinned Python packages"
REQ="$ROOT/$(lock macos.requirements.$ARCH)"
[ -f "$REQ" ] || die "Missing requirements file: $REQ"
"$PYBIN" -I -m pip install --quiet --require-hashes --no-deps --only-binary=:all: --no-warn-script-location -r "$REQ" \
  || die "Package installation failed (hashes are enforced; check the network and retry)."
# Remove packages that are no longer pinned, so the environment holds exactly the pinned set.
"$PYBIN" -I - "$REQ" <<'PY' || die "Could not remove packages that are no longer pinned."
import importlib.metadata as metadata, re, subprocess, sys
norm = lambda name: re.sub(r"[-_.]+", "-", name).lower()
wanted = {norm(line.split("==")[0]) for line in open(sys.argv[1], encoding="utf-8") if "==" in line and not line.startswith("#")}
stale = sorted({norm(d.metadata["Name"]) for d in metadata.distributions() if d.metadata["Name"]} - wanted - {"pip"})
if stale:
    print("  removing packages that are no longer pinned:", ", ".join(stale))
    subprocess.check_call([sys.executable, "-I", "-m", "pip", "uninstall", "-y", "-q", *stale])
PY
CERT_FILE="$("$PYBIN" -I -m certifi)"
export SSL_CERT_FILE="$CERT_FILE"
"$PYBIN" -I -c "import huggingface_hub; print('  huggingface_hub', huggingface_hub.__version__)" || die "huggingface_hub could not be imported."

echo "[4/6] Prism llama.cpp runtime ($ARCH)"
SERVER="$RT_DIR/$(lock macos.runtime.server_executable)"
WANT_VERSION="$(lock runtime.version_contains)"
RT_FILE="$(lock macos.runtime.archives.$ARCH.filename)"
RT_SHA="$(lock macos.runtime.archives.$ARCH.sha256)"
RT_ARCHIVE="$DL/$RT_FILE"
if ! installed "$RT_DIR" "$RT_SHA" || ! DYLD_LIBRARY_PATH="$RT_DIR" "$SERVER" --version 2>&1 | grep -qF "$WANT_VERSION"; then
  download "https://github.com/$(lock runtime.repository)/releases/download/$(lock runtime.release)/$RT_FILE" "$RT_ARCHIVE" "$RT_SHA"
  # A running model server from this folder would keep using the files that are about to be replaced.
  pkill -f "$SERVER" 2>/dev/null && echo "  stopped the running Bon model server" || true
  extract "$RT_ARCHIVE" "$RT_DIR" "$RT_SHA"
else
  echo "  already installed"
fi
VERSION_OUT="$(DYLD_LIBRARY_PATH="$RT_DIR" "$SERVER" --version 2>&1 || true)"
echo "$VERSION_OUT" | grep -qF "$WANT_VERSION" || die "Unexpected llama-server version: $VERSION_OUT"
echo "  $(echo "$VERSION_OUT" | head -1)"

echo "[5/6] Application self-check"
CONFIGURED="$("$PYBIN" -I -c "import runpy,sys; print(runpy.run_path(sys.argv[1])['DEFAULT_MODEL_TAG'])" "$ROOT/scripts/bon.py")" || die "scripts/bon.py failed to load."
[ "$CONFIGURED" = "$DEFAULT_TAG" ] || die "Default model mismatch: app '$CONFIGURED' vs lock '$DEFAULT_TAG'."
echo "  default model: $DEFAULT_TAG"

echo "[6/6] Default model"
if [ "$SKIP_MODEL" = "1" ]; then
  echo "  skipped (--skip-model); run: ./bon pull $DEFAULT_TAG"
else
  # The model is the large download; once it is present a rerun needs little space.
  MODEL_FILE="$MODEL_DIR/$("$PYBIN" -I -c "import json,sys; lock=json.load(open(sys.argv[1], encoding='utf-8')); print(lock['models']['tags'][lock['models']['default']]['file'])" "$LOCK")"
  if [ ! -f "$MODEL_FILE" ]; then
    [ "$FREE_KB" -ge $((MIN_GIB * 1024 * 1024)) ] 2>/dev/null || die "At least $MIN_GIB GiB of free space is required in this folder for the model."
  fi
  "$PYBIN" -I -B "$ROOT/scripts/bon.py" pull "$DEFAULT_TAG" || die "Model download/verification failed; rerun this script to resume."
fi

# Keep only the archives the lock file still pins; older versions are no longer needed.
for old in "$DL"/*.tar.gz "$DL"/*.partial; do
  [ -f "$old" ] || continue
  case "$old" in "$PY_ARCHIVE"|"$RT_ARCHIVE") ;; *) rm -f "$old" ;; esac
done
find "$PY_DIR" -type d -name __pycache__ -prune -exec rm -rf {} + 2>/dev/null || true
chmod +x "$ROOT/bon" 2>/dev/null || true
echo ""
echo "Setup complete. Start Bon with: $ROOT/bon"
echo "Other models are not pulled automatically: ./bon --help lists tags, then ./bon pull <tag>."
