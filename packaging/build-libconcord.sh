#!/bin/bash
# Build libconcord.so (arm64-v8a) from the Nowhere-patched Concord tree.
#
# Mirrors FlClash's official core build minus tsnet/Go: the official
# libconcord_tsnet.so is kept from the official APK (see swap-and-sign.sh,
# which pins its SHA-256), so no Go toolchain is needed here.
#
# Defaults reproduce the nowhere7 build in this repository's layout:
#   packaging/build-libconcord.sh
# Everything is parameterised for the next rebase; see --help.
#
# Toolchain pins (asserted, build fails on mismatch):
#   Android NDK r28c (Pkg.Revision 28.2.13676358), minSdk 24 clang
#   Rust: the channel pinned by <concord>/rust-toolchain.toml (1.100.0 for
#         the 0.9.7 baseline), resolved through rustup inside the tree.
#         Note the host's default rustc may be newer (1.100.1 was the host
#         default for nowhere4-6); what matters is the version rustup
#         selects inside the Concord tree, and that is what is asserted.
#
# tsnet pin: the official 0.9.7 arm64 libconcord_tsnet.so hashes to
# TSNET_SHA256 below. This is a packaging-time pin only, verified by
# swap-and-sign.sh against the library inside the official APK. It is
# deliberately NOT exported as CONCORD_TSNET_SHA256: upstream pins nothing
# on Android (crates/tsnet/build_plan.rs `pins()` excludes android, and a
# required build overrides the variable to empty), because the library
# ships inside the signed APK and is loaded by bare name through the
# Android linker namespace. Injecting a runtime pin would switch the
# loader to reading the bare filename relative to the working directory
# and staging a copy in the temp directory, which cannot find the
# APK-bundled library on Android and would break every Tailscale dial.
# --tsnet-runtime-pin exists only to experiment with that knowingly.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(dirname "$SCRIPT_DIR")"

VERSION="${NOWHERE_VERSION:-nowhere7}"
CONCORD_DIR="${CONCORD_DIR:-$ROOT_DIR/concord-097}"
NDK="${ANDROID_NDK_HOME:-$SCRIPT_DIR/toolchain/android-ndk-r28c}"
JOBS="${JOBS:-2}"
EXPECTED_NDK_RELEASE="${EXPECTED_NDK_RELEASE:-r28c}"
EXPECTED_NDK_REVISION="${EXPECTED_NDK_REVISION:-28.2.13676358}"
TSNET_SHA256="${TSNET_SHA256:-8fc72e13664da287fad68747ccacec9e9f5a172776429c6edaa9ea623f6b9a24}"
TSNET_RUNTIME_PIN=0
ALLOW_TOOLCHAIN_MISMATCH=0
# Fixed default so zip entry timestamps and embedded build stamps do not
# depend on when the build ran (1980-01-01T00:00:00Z, the zip epoch).
export SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-315532800}"

usage() {
  cat <<'EOF'
Usage: build-libconcord.sh [options]
  --version <nowhereN>     release label (default: nowhere7, env NOWHERE_VERSION)
  --concord-dir <dir>      patched Concord tree (default: ../concord-097, env CONCORD_DIR)
  --ndk <dir>              Android NDK r28c (default: env ANDROID_NDK_HOME or
                           ./toolchain/android-ndk-r28c next to this script)
  --jobs <n>               cargo -j (default: 2, env JOBS)
  --tsnet-sha256 <hex>     expected official libconcord_tsnet.so SHA-256
                           (packaging-time pin; recorded, verified at swap time)
  --tsnet-runtime-pin      EXPERIMENTAL: export CONCORD_TSNET_SHA256 into the
                           core. Breaks Tailscale library loading on Android
                           (see header comment); not used for releases.
  --allow-toolchain-mismatch
                           warn instead of failing on NDK/Rust version mismatch
Environment: SOURCE_DATE_EPOCH (default 315532800) is honoured and exported.
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --version) VERSION="$2"; shift 2 ;;
    --concord-dir) CONCORD_DIR="$2"; shift 2 ;;
    --ndk) NDK="$2"; shift 2 ;;
    --jobs) JOBS="$2"; shift 2 ;;
    --tsnet-sha256) TSNET_SHA256="$2"; shift 2 ;;
    --tsnet-runtime-pin) TSNET_RUNTIME_PIN=1; shift ;;
    --allow-toolchain-mismatch) ALLOW_TOOLCHAIN_MISMATCH=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

fail() { echo "error: $*" >&2; exit 1; }
mismatch() {
  if [ "$ALLOW_TOOLCHAIN_MISMATCH" = 1 ]; then
    echo "warning: $* (--allow-toolchain-mismatch)" >&2
  else
    fail "$*"
  fi
}

[ -d "$CONCORD_DIR/crates" ] || fail "Concord tree not found: $CONCORD_DIR (use --concord-dir)"
CONCORD_DIR="$(cd "$CONCORD_DIR" && pwd)"
[ -d "$NDK/toolchains/llvm/prebuilt" ] || fail "NDK not found: $NDK (use --ndk or ANDROID_NDK_HOME)"
NDK="$(cd "$NDK" && pwd)"

# --- NDK pin -------------------------------------------------------------
if [ -f "$NDK/source.properties" ]; then
  ndk_release="$(sed -n 's/^Pkg\.ReleaseName *= *//p' "$NDK/source.properties" | tr -d '\r')"
  ndk_revision="$(sed -n 's/^Pkg\.Revision *= *//p' "$NDK/source.properties" | tr -d '\r')"
  [ "$ndk_release" = "$EXPECTED_NDK_RELEASE" ] \
    || mismatch "NDK release is '${ndk_release:-unknown}', expected $EXPECTED_NDK_RELEASE"
  [ "$ndk_revision" = "$EXPECTED_NDK_REVISION" ] \
    || mismatch "NDK revision is '${ndk_revision:-unknown}', expected $EXPECTED_NDK_REVISION"
else
  mismatch "no source.properties in NDK at $NDK; cannot verify r28c pin"
fi

case "$(uname -s)-$(uname -m)" in
  Linux-x86_64)  HOST_TAG="linux-x86_64" ;;
  Darwin-x86_64) HOST_TAG="darwin-x86_64" ;;
  Darwin-arm64)  HOST_TAG="darwin-arm64" ;;
  *) fail "unsupported build host: $(uname -s)-$(uname -m)" ;;
esac
NDKBIN="$NDK/toolchains/llvm/prebuilt/$HOST_TAG/bin"
[ -x "$NDKBIN/aarch64-linux-android24-clang" ] \
  || fail "NDK clang for $HOST_TAG not found under $NDKBIN"

# --- Rust pin ------------------------------------------------------------
export PATH="$HOME/.cargo/bin:$PATH"
command -v cargo >/dev/null || fail "cargo not on PATH (install rustup)"
pinned_rust="$(sed -n 's/^channel *= *"\([^"]*\)".*/\1/p' "$CONCORD_DIR/rust-toolchain.toml" | head -1)"
[ -n "$pinned_rust" ] || fail "no channel pin in $CONCORD_DIR/rust-toolchain.toml"
# rustup resolves the toolchain from the tree's rust-toolchain.toml.
actual_rust="$(cd "$CONCORD_DIR" && rustc --version | awk '{print $2}')"
[ "$actual_rust" = "$pinned_rust" ] \
  || mismatch "rustc inside Concord tree is $actual_rust, rust-toolchain.toml pins $pinned_rust"
echo "toolchain: NDK ${ndk_release:-?} (${ndk_revision:-?}), rustc $actual_rust (pin $pinned_rust), version $VERSION"
echo "tsnet packaging pin: $TSNET_SHA256 (verified by swap-and-sign.sh; no runtime pin on Android)"

# --- Build environment (same variables FlClash's cargoCore / Concord CI set)
export ANDROID_NDK_HOME="$NDK" ANDROID_NDK_ROOT="$NDK" NDK_HOME="$NDK"
export PATH="$NDKBIN:$PATH"
export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$NDKBIN/aarch64-linux-android24-clang"
export CC_aarch64_linux_android="$NDKBIN/aarch64-linux-android24-clang"
export CXX_aarch64_linux_android="$NDKBIN/aarch64-linux-android24-clang++"
export AR_aarch64_linux_android="$NDKBIN/llvm-ar"
export RANLIB_aarch64_linux_android="$NDKBIN/llvm-ranlib"
export BORING_BSSL_RUST_CPPLIB="c++_static"
export CONCORD_PRODUCT_NAME="FlClash"
export CARGO_INCREMENTAL=0
export ZERO_AR_DATE=1

# Path remapping: keep build-machine absolute paths out of the library.
# Longest prefixes first. C/C++ (BoringSSL) gets the same treatment via
# -ffile-prefix-map; __FILE__ in vendored C sources is the usual leak.
REMAPS="--remap-path-prefix=$CONCORD_DIR=concord"
REMAPS="$REMAPS --remap-path-prefix=$ROOT_DIR=."
REMAPS="$REMAPS --remap-path-prefix=$HOME/.cargo=.cargo"
REMAPS="$REMAPS --remap-path-prefix=$HOME/.rustup=.rustup"
REMAPS="$REMAPS --remap-path-prefix=$NDK=.ndk"
REMAPS="$REMAPS --remap-path-prefix=$HOME=~"
export CARGO_TARGET_AARCH64_LINUX_ANDROID_RUSTFLAGS="$REMAPS"
export CFLAGS_aarch64_linux_android="-DNDEBUG -ffile-prefix-map=$CONCORD_DIR=concord -ffile-prefix-map=$HOME/.cargo=.cargo -ffile-prefix-map=$NDK=.ndk -ffile-prefix-map=$HOME=~"
export CXXFLAGS_aarch64_linux_android="$CFLAGS_aarch64_linux_android"

# CMake toolchain file shipped next to this script; it reads
# $ENV{ANDROID_NDK_HOME}, so nothing machine-specific is written into the
# repository (the old script overwrote it with an absolute NDK path).
export CMAKE_TOOLCHAIN_FILE_aarch64_linux_android="$SCRIPT_DIR/android.toolchain.cmake"
[ -f "$CMAKE_TOOLCHAIN_FILE_aarch64_linux_android" ] \
  || fail "missing $CMAKE_TOOLCHAIN_FILE_aarch64_linux_android"
export BINDGEN_EXTRA_CLANG_ARGS_aarch64_linux_android="--sysroot=$NDK/toolchains/llvm/prebuilt/$HOST_TAG/sysroot --target=aarch64-linux-android24"

if [ "$TSNET_RUNTIME_PIN" = 1 ]; then
  echo "warning: --tsnet-runtime-pin exports CONCORD_TSNET_SHA256; on Android this" >&2
  echo "         breaks loading the APK-bundled tsnet library (see header)." >&2
  export CONCORD_TSNET_SHA256="$TSNET_SHA256"
else
  # Make sure a stray caller value cannot silently become a runtime pin.
  unset CONCORD_TSNET_SHA256 CONCORD_TSNET_REQUIRED CONCORD_DIST_RELEASE
fi

cd "$CONCORD_DIR"
time cargo build --release --locked -j "$JOBS" -p concord-android --target aarch64-linux-android

LIB="$CONCORD_DIR/target/aarch64-linux-android/release/libconcord.so"
[ -f "$LIB" ] || fail "build finished but $LIB is missing"
ls -l "$LIB"
sha256sum "$LIB"
echo "built libconcord.so for $VERSION (SOURCE_DATE_EPOCH=$SOURCE_DATE_EPOCH)"
