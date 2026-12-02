#!/bin/bash
# Bypass – bootstrap a fresh clone so that ./build.sh can build Bypass.app.
#
# What it does (each step is skipped when its output already exists; FORCE=1 redoes everything):
#   1. checks: Apple Silicon, Xcode Command Line Tools, Homebrew
#   2. installs the Homebrew packages that are missing (static libs + build tools)
#   3. fetches chiaki-ng v1.10.1 into fernspiel/chiaki-ng (git submodule) plus only the
#      nested submodules libchiaki needs: curl, gf-complete, jerasure, nanopb
#   4. creates a Python venv (fernspiel/venv) with the protobuf runtime that matches the
#      installed protoc (needed by the nanopb code generator)
#   5. configures + builds chiaki-lib with CMake/Ninja into fernspiel/build
#   6. builds fernspiel/build/libpr.a from fernspiel/pr_shim.c
#   7. downloads Google WebRTC M158 (stasel/WebRTC build), verifies its SHA-256 and
#      extracts an arm64-only fernspiel/webrtc/mac/WebRTC.framework
#
# Environment overrides (all optional):
#   CHIAKI_SRC     git URL or local path to clone chiaki-ng from (default: upstream GitHub).
#                  A local path is also used for the nested submodules (offline builds).
#   WEBRTC_ZIP     path to an already downloaded WebRTC-M158.xcframework.zip (checksum still verified)
#   BYPASS_PYTHON  Python interpreter that already has a matching protobuf (skips the venv)
#   MACOS_ZIEL     deployment target for libpr.a (default 15.4, must match build.sh)
#   FORCE=1        rebuild everything
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT=$(pwd)
FERN="$ROOT/fernspiel"

CHIAKI_TAG=v1.10.1
CHIAKI_COMMIT=f30da0aaeb96fc0026cc03683153f682352e7d7c
CHIAKI_URL_DEFAULT=https://github.com/chiaki-ng/chiaki-ng.git
CHIAKI_SUBMODULES="third-party/curl third-party/gf-complete third-party/jerasure third-party/nanopb"

WEBRTC_URL=https://github.com/stasel/WebRTC/releases/download/158.0.0/WebRTC-M158.xcframework.zip
WEBRTC_SHA256=dd26ba28fb9c8dbc82f4be3085e8d112a4e2a4e654e1786a9977a748c24c4912

BREW_PACKAGES="opus json-c miniupnpc libevent openssl@3 cmake ninja protobuf pkgconf"
MACOS_ZIEL=${MACOS_ZIEL:-15.4}
FORCE=${FORCE:-0}

step() { printf '\n==> %s\n' "$*"; }
fail() { printf 'error: %s\n' "$*" >&2; exit 1; }

# ---------------------------------------------------------------- 1. checks
step "Checking requirements"
[ "$(uname -s)" = Darwin ] || fail "Bypass builds on macOS only."
[ "$(uname -m)" = arm64 ] || fail "Bypass needs an Apple Silicon Mac (arm64). Under Rosetta? Run from a native arm64 shell."
xcode-select -p >/dev/null 2>&1 || fail "Xcode Command Line Tools missing – run: xcode-select --install"
command -v swiftc >/dev/null 2>&1 || fail "swiftc not found – install Xcode or the Command Line Tools."
command -v git >/dev/null 2>&1 || fail "git not found."
command -v brew >/dev/null 2>&1 || fail "Homebrew missing – see https://brew.sh"
B=$(brew --prefix)
echo "ok: arm64, $(xcode-select -p), Homebrew at $B"

# ---------------------------------------------------------------- 2. Homebrew packages
step "Homebrew packages"
missing=""
for p in $BREW_PACKAGES; do
  brew list --versions "$p" >/dev/null 2>&1 || missing="$missing $p"
done
if [ -n "$missing" ]; then
  echo "installing:$missing"
  # shellcheck disable=SC2086
  brew install $missing
else
  echo "all present: $BREW_PACKAGES"
fi
for f in opt/opus/lib/libopus.a opt/json-c/lib/libjson-c.a opt/miniupnpc/lib/libminiupnpc.a \
         opt/libevent/lib/libevent.a opt/libevent/lib/libevent_pthreads.a \
         opt/openssl@3/lib/libssl.a opt/openssl@3/lib/libcrypto.a; do
  [ -f "$B/$f" ] || fail "static library missing: $B/$f (try: brew reinstall $(echo "$f" | cut -d/ -f2))"
done
export PATH="$B/bin:$PATH"

# ---------------------------------------------------------------- 3. chiaki-ng source
step "chiaki-ng $CHIAKI_TAG"
CHIAKI="$FERN/chiaki-ng"
is_local_src() { [ -n "${CHIAKI_SRC:-}" ] && [ -d "${CHIAKI_SRC}" ]; }

if [ ! -e "$CHIAKI/.git" ]; then
  if [ -z "${CHIAKI_SRC:-}" ] && git -C "$ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1 \
     && [ -f "$ROOT/.gitmodules" ] && grep -q 'fernspiel/chiaki-ng' "$ROOT/.gitmodules"; then
    echo "initialising submodule fernspiel/chiaki-ng"
    git -C "$ROOT" submodule update --init fernspiel/chiaki-ng
  else
    src=${CHIAKI_SRC:-$CHIAKI_URL_DEFAULT}
    echo "cloning chiaki-ng from ${src/#$HOME/~}"
    rm -rf "$CHIAKI"
    if is_local_src; then
      git clone --quiet --shared --no-checkout "$src" "$CHIAKI"
    else
      git clone --quiet --no-checkout --filter=blob:none "$src" "$CHIAKI"
    fi
    git -C "$CHIAKI" -c advice.detachedHead=false checkout --quiet "$CHIAKI_COMMIT"
  fi
fi
head=$(git -C "$CHIAKI" rev-parse HEAD)
[ "$head" = "$CHIAKI_COMMIT" ] || fail "fernspiel/chiaki-ng is at $head, expected $CHIAKI_TAG ($CHIAKI_COMMIT)."
echo "ok: chiaki-ng at $CHIAKI_TAG (${head:0:7})"

for sm in $CHIAKI_SUBMODULES; do
  if [ -e "$CHIAKI/$sm/.git" ]; then continue; fi
  echo "submodule $sm"
  git -C "$CHIAKI" submodule init "$sm" >/dev/null
  if is_local_src; then
    # offline: take the nested submodule from the local source checkout
    git -C "$CHIAKI" config "submodule.$sm.url" "$CHIAKI_SRC/$sm"
    git -C "$CHIAKI" -c protocol.file.allow=always submodule update --quiet "$sm"
  else
    git -C "$CHIAKI" submodule update --quiet --depth 1 "$sm" \
      || git -C "$CHIAKI" submodule update --quiet "$sm"
  fi
done
[ -f "$CHIAKI/LICENSES/AGPL-3.0-only-OpenSSL.txt" ] || fail "chiaki-ng license texts missing."

# ---------------------------------------------------------------- 4. Python + protobuf for nanopb
step "Python for the nanopb generator"
protoc_ver=$(protoc --version | awk '{print $2}')         # e.g. 36.2
pminor=${protoc_ver%%.*}; ppatch=${protoc_ver#*.}; ppatch=${ppatch%%.*}
# protobuf-python major for a given protoc minor (protobuf's version scheme)
if   [ "$pminor" -ge 34 ]; then pmajor=7
elif [ "$pminor" -ge 30 ]; then pmajor=6
elif [ "$pminor" -ge 26 ]; then pmajor=5
else pmajor=4; fi

if [ -n "${BYPASS_PYTHON:-}" ]; then
  PY=$BYPASS_PYTHON
else
  VENV="$FERN/venv"
  if [ "$FORCE" = 1 ] || [ ! -x "$VENV/bin/python3" ]; then
    rm -rf "$VENV"
    base=python3
    [ -x "$B/bin/python3" ] && base="$B/bin/python3"
    "$base" -m venv "$VENV"
  fi
  PY="$VENV/bin/python3"
  if ! "$PY" -c 'import google.protobuf' >/dev/null 2>&1; then
    "$PY" -m pip install --quiet --disable-pip-version-check "protobuf==$pmajor.$pminor.$ppatch" \
      || "$PY" -m pip install --quiet --disable-pip-version-check "protobuf>=$pmajor.$pminor,<$((pmajor + 1))"
  fi
fi
"$PY" -c 'import google.protobuf as p, sys; print("ok: python", sys.version.split()[0], "protobuf", p.__version__)' \
  || fail "Python at $PY has no protobuf module."
export PATH="$(dirname "$PY"):$PATH"

# ---------------------------------------------------------------- 5. chiaki-lib
step "Building chiaki-lib (CMake + Ninja)"
BUILD="$FERN/build"
if [ "$FORCE" = 1 ] || [ ! -f "$BUILD/lib/libchiaki.a" ]; then
  [ "$FORCE" = 1 ] && rm -rf "$BUILD"
  export PKG_CONFIG_PATH="$B/opt/openssl@3/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
  # -ffile-prefix-map keeps local paths out of the static libraries
  cmake -S "$CHIAKI" -B "$BUILD" -G Ninja -Wno-dev \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_C_FLAGS="-ffile-prefix-map=$FERN=fernspiel -fmacro-prefix-map=$FERN=fernspiel" \
    -DCHIAKI_ENABLE_GUI=OFF -DCHIAKI_ENABLE_CLI=OFF -DCHIAKI_ENABLE_TESTS=OFF \
    -DCHIAKI_ENABLE_ANDROID=OFF -DCHIAKI_ENABLE_BOREALIS=OFF -DCHIAKI_ENABLE_STEAM_SHORTCUT=OFF \
    -DCHIAKI_ENABLE_FFMPEG_DECODER=OFF -DCHIAKI_ENABLE_PI_DECODER=OFF \
    -DCHIAKI_ENABLE_SETSU=OFF -DCHIAKI_ENABLE_SPEEX=OFF -DCHIAKI_ENABLE_STEAMDECK_NATIVE=OFF \
    -DCHIAKI_ENABLE_RUDP=ON -DCHIAKI_LIB_ENABLE_OPUS=ON -DCHIAKI_LIB_ENABLE_MBEDTLS=OFF \
    -DCHIAKI_USE_SYSTEM_CURL=OFF -DCHIAKI_USE_SYSTEM_JERASURE=OFF -DCHIAKI_USE_SYSTEM_NANOPB=OFF \
    -DOPENSSL_ROOT_DIR="$B/opt/openssl@3" \
    -DOpus_INCLUDE_DIRS="$B/opt/opus/include" -DOpus_LIBRARIES="$B/opt/opus/lib/libopus.a" \
    -DPYTHON_EXECUTABLE="$PY" -DPROTOC="$B/bin/protoc"
  ninja -C "$BUILD" chiaki-lib
fi
for f in lib/libchiaki.a third-party/curl/lib/libcurl.a third-party/libjerasure.a \
         third-party/libgf_complete.a third-party/nanopb/libprotobuf-nanopb.a; do
  [ -f "$BUILD/$f" ] || fail "missing after build: fernspiel/build/$f"
done
echo "ok: libchiaki + curl, jerasure, gf-complete, nanopb"

# ---------------------------------------------------------------- 6. libpr.a
step "Building libpr.a (pr_shim.c)"
if [ "$FORCE" = 1 ] || [ ! -f "$BUILD/libpr.a" ] || [ "$FERN/pr_shim.c" -nt "$BUILD/libpr.a" ] || [ "$FERN/pr_shim.h" -nt "$BUILD/libpr.a" ]; then
  cc -c -O2 -target "arm64-apple-macos$MACOS_ZIEL" \
    -ffile-prefix-map="$FERN=fernspiel" -fmacro-prefix-map="$FERN=fernspiel" \
    -I"$CHIAKI/lib/include" -I"$BUILD/lib/include" \
    "$FERN/pr_shim.c" -o "$BUILD/pr_shim.o"
  rm -f "$BUILD/libpr.a"
  ar rcs "$BUILD/libpr.a" "$BUILD/pr_shim.o"
fi
echo "ok: fernspiel/build/libpr.a"

# ---------------------------------------------------------------- 7. WebRTC
step "Google WebRTC M158 (arm64)"
W="$FERN/webrtc"
FW="$W/mac/WebRTC.framework"
if [ "$FORCE" = 1 ] || [ ! -f "$FW/Versions/A/WebRTC" ] || [ ! -f "$W/entpackt/WebRTC.xcframework/LICENSE" ]; then
  mkdir -p "$W"
  zip="${WEBRTC_ZIP:-$W/WebRTC-M158.xcframework.zip}"
  if [ ! -f "$zip" ]; then
    echo "downloading $WEBRTC_URL"
    curl -fL --retry 3 -o "$zip.part" "$WEBRTC_URL"
    mv "$zip.part" "$zip"
  fi
  sum=$(shasum -a 256 "$zip" | awk '{print $1}')
  [ "$sum" = "$WEBRTC_SHA256" ] || fail "WebRTC zip checksum mismatch: got $sum, expected $WEBRTC_SHA256"
  echo "ok: SHA-256 verified"
  rm -rf "$W/entpackt" "$W/mac"
  mkdir -p "$W/entpackt" "$W/mac"
  ditto -x -k "$zip" "$W/entpackt"
  ditto "$W/entpackt/WebRTC.xcframework/macos-x86_64_arm64/WebRTC.framework" "$FW"
  lipo -thin arm64 "$FW/Versions/A/WebRTC" -output "$FW/Versions/A/WebRTC.arm64"
  mv "$FW/Versions/A/WebRTC.arm64" "$FW/Versions/A/WebRTC"
  # only the macOS slice and the license are needed; drop the iOS slices
  find "$W/entpackt/WebRTC.xcframework" -mindepth 1 -maxdepth 1 -type d -exec rm -rf {} +
fi
lipo -info "$FW/WebRTC" | grep -q 'arm64$' || fail "WebRTC.framework is not arm64-only."
echo "ok: fernspiel/webrtc/mac/WebRTC.framework"

step "Done – now run ./build.sh"
