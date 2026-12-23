#!/bin/bash
# Build libconcord.so (arm64-v8a) from the Nowhere-patched Concord tree.
#
# Mirrors FlClash's official core build minus tsnet/Go: the official
# libconcord_tsnet.so is kept from the official APK (see swap-and-sign.sh,
# which pins its SHA-256), so no Go toolchain is needed here.
#
# Defaults reproduce the nowhere9 build in this repository's layout:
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
# Source identity (asserted, build fails on mismatch): the Concord tree
# must be a git checkout at EXPECTED_CONCORD_COMMIT (the FlClash 0.9.7
# submodule commit) with nowhere-concord-097.patch applied exactly
# (`git apply --reverse --check`) and nothing else changed: the set of
# paths git reports modified, staged or untracked must equal the set
# of paths the patch touches, so a file outside the patch (an extra
# .cargo/config.toml, a stray build.rs) fails the build. When no patch
# file is present only the patch's marker files are checked, which is
# weaker. This stops an arbitrary or stale tree from being built and
# later signed as a release by accident; it is a consistency check,
# not provenance -- it cannot prove who built a library, and the
# build record it feeds is unsigned. Use --allow-source-mismatch only
# for local experiments, never releases. --check-source-only runs
# just these source checks and exits (no NDK or build needed).
#
# Toolchain binary hashes: clang/ld.lld/rustc/cargo SHA-256 are recorded
# in the build record next to libconcord.so and, on linux-x86_64,
# asserted against the values observed from the toolchain that built
# the published releases (NDK r28c from dl.google.com, rustup-managed
# Rust 1.100.0; rustup itself verifies component hashes on install, and
# the NDK zip's official SHA-1 is in README). These are recorded
# observations, not vendor-published per-binary hashes -- no such list
# exists for the NDK or rustup components -- so they detect a changed
# toolchain, they do not prove a pristine one. Override with
# EXPECTED_CLANG_SHA256 / EXPECTED_LLD_SHA256 / EXPECTED_RUSTC_SHA256 /
# EXPECTED_CARGO_SHA256 ("none" skips that binary).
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

# Signing secrets are never needed to build; do not let cargo build
# scripts inherit them from the caller's environment.
unset KEYSTORE_PASSWORD KEY_PASSWORD KEYSTORE_PASSWORD_FILE KEY_PASSWORD_FILE

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(dirname "$SCRIPT_DIR")"

VERSION="${NOWHERE_VERSION:-nowhere9}"
CONCORD_DIR="${CONCORD_DIR:-$ROOT_DIR/concord-097}"
NDK="${ANDROID_NDK_HOME:-$SCRIPT_DIR/toolchain/android-ndk-r28c}"
JOBS="${JOBS:-2}"
EXPECTED_NDK_RELEASE="${EXPECTED_NDK_RELEASE:-r28c}"
EXPECTED_NDK_REVISION="${EXPECTED_NDK_REVISION:-28.2.13676358}"
TSNET_SHA256="${TSNET_SHA256:-8fc72e13664da287fad68747ccacec9e9f5a172776429c6edaa9ea623f6b9a24}"
TSNET_RUNTIME_PIN=0
ALLOW_TOOLCHAIN_MISMATCH=0
ALLOW_SOURCE_MISMATCH=0
CHECK_SOURCE_ONLY=0
EXPECTED_CONCORD_COMMIT="${EXPECTED_CONCORD_COMMIT:-75f4014f32e149732979cf167485820199263400}"
PATCH_FILE="${PATCH_FILE:-}"  # default: ../nowhere-concord-097.patch if present
# Observed linux-x86_64 toolchain binary hashes (see header). Other
# hosts record hashes without asserting.
EXPECTED_CLANG_SHA256="${EXPECTED_CLANG_SHA256:-6156dd4e5e466333197a00b8d20bca72c292186643b749dcaaa3aa9164afb1de}"
EXPECTED_LLD_SHA256="${EXPECTED_LLD_SHA256:-0bb0398c038e4c8b5e01e61061f6d9349961fb495efb4cbf2552e36058acf0be}"
EXPECTED_RUSTC_SHA256="${EXPECTED_RUSTC_SHA256:-5073422953727c9427a76b7fce03aa9404da46315e5a1e4965389512a41e8db0}"
EXPECTED_CARGO_SHA256="${EXPECTED_CARGO_SHA256:-84d55d77232a921da96bcf2e1f78532ef5c5221803aae4448d9e220d48ebd808}"
# Fixed default so zip entry timestamps and embedded build stamps do not
# depend on when the build ran (1980-01-01T00:00:00Z, the zip epoch).
export SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-315532800}"

usage() {
  cat <<'EOF'
Usage: build-libconcord.sh [options]
  --version <nowhereN>     release label (default: nowhere9, env NOWHERE_VERSION)
  --concord-dir <dir>      patched Concord tree (default: ../concord-097, env CONCORD_DIR)
  --ndk <dir>              Android NDK r28c (default: env ANDROID_NDK_HOME or
                           ./toolchain/android-ndk-r28c next to this script)
  --jobs <n>               cargo -j (default: 2, env JOBS)
  --tsnet-sha256 <hex>     expected official libconcord_tsnet.so SHA-256
                           (packaging-time pin; recorded, verified at swap time)
  --tsnet-runtime-pin      EXPERIMENTAL: export CONCORD_TSNET_SHA256 into the
                           core. Breaks Tailscale library loading on Android
                           (see header comment); not used for releases.
  --expected-concord-commit <sha>
                           Concord baseline commit (default: 75f4014...63400,
                           env EXPECTED_CONCORD_COMMIT)
  --patch-file <path>      integration patch that must be applied exactly
                           (default: ../nowhere-concord-097.patch, env PATCH_FILE)
  --allow-source-mismatch  warn instead of failing on Concord commit /
                           patch-applied mismatch (experiments only)
  --allow-toolchain-mismatch
                           warn instead of failing on NDK/Rust version or
                           toolchain binary hash mismatch
  --check-source-only      run the source-identity checks (baseline
                           commit, patch applied, tree exactly
                           baseline + patch) and exit; no build
Environment: SOURCE_DATE_EPOCH (default 315532800) is honoured and exported.
EOF
}

need_arg() { # option-name remaining-argc
  if [ "$2" -lt 2 ]; then
    echo "error: option $1 requires a value" >&2
    usage >&2
    exit 2
  fi
}
while [ $# -gt 0 ]; do
  case "$1" in
    --version) need_arg "$1" $#; VERSION="$2"; shift 2 ;;
    --concord-dir) need_arg "$1" $#; CONCORD_DIR="$2"; shift 2 ;;
    --ndk) need_arg "$1" $#; NDK="$2"; shift 2 ;;
    --jobs) need_arg "$1" $#; JOBS="$2"; shift 2 ;;
    --tsnet-sha256) need_arg "$1" $#; TSNET_SHA256="$2"; shift 2 ;;
    --expected-concord-commit) need_arg "$1" $#; EXPECTED_CONCORD_COMMIT="$2"; shift 2 ;;
    --patch-file) need_arg "$1" $#; PATCH_FILE="$2"; shift 2 ;;
    --tsnet-runtime-pin) TSNET_RUNTIME_PIN=1; shift ;;
    --allow-source-mismatch) ALLOW_SOURCE_MISMATCH=1; shift ;;
    --allow-toolchain-mismatch) ALLOW_TOOLCHAIN_MISMATCH=1; shift ;;
    --check-source-only) CHECK_SOURCE_ONLY=1; shift ;;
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
source_mismatch() {
  if [ "$ALLOW_SOURCE_MISMATCH" = 1 ]; then
    echo "warning: $* (--allow-source-mismatch; do not sign this as a release)" >&2
  else
    fail "$*"
  fi
}
sha256_of() { sha256sum "$1" | awk '{print $1}'; }
check_binary_hash() { # name path expected
  local actual
  actual="$(sha256_of "$2")"
  echo "toolchain binary: $1 sha256 $actual" >&2
  if [ "$3" = none ]; then
    echo "warning: $1 hash check skipped (expected=none)" >&2
  elif [ "$(uname -s)-$(uname -m)" != Linux-x86_64 ]; then
    echo "note: $1 hash recorded only; pinned values are linux-x86_64" >&2
  elif [ "$actual" != "$3" ]; then
    mismatch "$1 binary SHA-256 is $actual, expected $3 (toolchain changed? see header)"
  fi
  printf '%s' "$actual"
}

# The reverse-check proves the patch files' contents; it does not see
# files outside the patch (an extra .cargo/config.toml, a stray
# build.rs, a deleted file the patch never touched). The patch is
# uncommitted by design, so "clean" cannot mean an empty status: the
# set of paths git reports changed, staged or untracked must equal
# the set of paths the patch touches, no more and no less. Ignored
# files under .cargo/ are checked too, since an ignored cargo config
# would otherwise inject build settings invisibly. This is a
# consistency check, not provenance: it shows the tree is baseline
# plus this patch, not who built or signed anything.
verify_tree_matches_patch() { # concord-dir patch-file
  python3 - "$1" "$2" <<'PYEOF'
import subprocess, sys

tree, patch = sys.argv[1], sys.argv[2]

def git(*args):
    return subprocess.run(["git", "-C", tree, *args],
                          capture_output=True, check=True).stdout

def records(raw):
    return [rec for rec in raw.split(b"\0") if rec]

patch_paths = set()
recs = records(git("apply", "--numstat", "-z", patch))
at = 0
while at < len(recs):
    fields = recs[at].split(b"\t", 2)
    at += 1
    if len(fields) < 3:
        continue
    if fields[2]:
        patch_paths.add(fields[2])
    else:
        # Rename/copy: the path field is empty and the old and new
        # names follow as their own records.
        for _ in range(2):
            if at < len(recs):
                patch_paths.add(recs[at])
                at += 1

status_paths = set()
recs = records(git("status", "--porcelain=v1", "-z",
                   "--untracked-files=all"))
at = 0
while at < len(recs):
    rec = recs[at]
    at += 1
    status_paths.add(rec[3:])
    if b"R" in rec[:2] or b"C" in rec[:2]:
        # Rename/copy: the original name follows as its own record.
        if at < len(recs):
            status_paths.add(recs[at])
            at += 1

ignored_cargo = records(git("ls-files", "--others", "--ignored",
                            "--exclude-standard", "-z", "--", ".cargo"))

def show(paths):
    return ", ".join(sorted(p.decode("utf-8", "surrogateescape")
                            for p in paths)[:20])

extra = status_paths - patch_paths
missing = patch_paths - status_paths
ok = True
if extra:
    ok = False
    print(f"error: files changed outside the patch: {show(extra)}",
          file=sys.stderr)
if missing:
    ok = False
    print(f"error: patch files not changed in the tree: {show(missing)}",
          file=sys.stderr)
if ignored_cargo:
    ok = False
    print(f"error: ignored files under .cargo/: {show(ignored_cargo)}",
          file=sys.stderr)
if ok:
    print(f"source: tree is exactly baseline + patch "
          f"({len(patch_paths)} paths, no file outside the patch)")
sys.exit(0 if ok else 1)
PYEOF
}

[ -d "$CONCORD_DIR/crates" ] || fail "Concord tree not found: $CONCORD_DIR (use --concord-dir)"
CONCORD_DIR="$(cd "$CONCORD_DIR" && pwd)"

case "$TSNET_SHA256" in
  *[!0-9a-f]*|'') fail "--tsnet-sha256 must be 64 lowercase hex characters: '$TSNET_SHA256'" ;;
esac
[ "${#TSNET_SHA256}" = 64 ] || fail "--tsnet-sha256 must be 64 lowercase hex characters: '$TSNET_SHA256'"
if [ "$TSNET_RUNTIME_PIN" = 1 ] && [ -z "$TSNET_SHA256" ]; then
  fail "--tsnet-runtime-pin requires a --tsnet-sha256 value"
fi

# --- Source identity: baseline commit + patch applied ---------------------
[ -n "$PATCH_FILE" ] || PATCH_FILE="$ROOT_DIR/nowhere-concord-097.patch"
case "$PATCH_FILE" in
  /*) ;;
  *) PATCH_FILE="$PWD/$PATCH_FILE" ;;
esac
PATCH_SHA256=""
if git -C "$CONCORD_DIR" rev-parse --git-dir >/dev/null 2>&1; then
  concord_head="$(git -C "$CONCORD_DIR" rev-parse HEAD)"
  [ "$concord_head" = "$EXPECTED_CONCORD_COMMIT" ] \
    || source_mismatch "Concord HEAD is $concord_head, expected $EXPECTED_CONCORD_COMMIT (wrong baseline? see --expected-concord-commit)"
  echo "source: Concord HEAD $concord_head"
else
  concord_head="unknown"
  source_mismatch "Concord tree at $CONCORD_DIR is not a git checkout; cannot verify baseline commit $EXPECTED_CONCORD_COMMIT"
fi
if [ -f "$PATCH_FILE" ]; then
  PATCH_SHA256="$(sha256_of "$PATCH_FILE")"
  if git -C "$CONCORD_DIR" apply --reverse --check "$PATCH_FILE" 2>/dev/null; then
    echo "source: patch $(basename "$PATCH_FILE") applied exactly (sha256 $PATCH_SHA256)"
    command -v python3 >/dev/null \
      || fail "python3 not on PATH (used for the tree-matches-patch check)"
    verify_tree_matches_patch "$CONCORD_DIR" "$PATCH_FILE" \
      || source_mismatch "Concord tree is not exactly baseline + patch (see above; commit or remove the extra changes, or regenerate the patch)"
  else
    source_mismatch "patch $PATCH_FILE is not applied exactly to $CONCORD_DIR (reverse-check failed; tree differs from the published patch)"
  fi
else
  echo "warning: patch file not found: $PATCH_FILE; falling back to marker files" >&2
  for marker in crates/proxy/src/nowhere/mod.rs crates/config/src/ajson/mod.rs \
                crates/config/src/proxy/parse/nowhere.rs; do
    [ -f "$CONCORD_DIR/$marker" ] \
      || source_mismatch "patch marker missing: $CONCORD_DIR/$marker (patch not applied?)"
  done
  echo "source: patch marker files present (no patch file to reverse-check)"
fi

if [ "$CHECK_SOURCE_ONLY" = 1 ]; then
  echo "source checks passed for $VERSION (no build performed)"
  exit 0
fi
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
CLANG_SHA256="$(check_binary_hash clang "$NDKBIN/clang" "$EXPECTED_CLANG_SHA256")"
LLD_SHA256="$(check_binary_hash ld.lld "$NDKBIN/ld.lld" "$EXPECTED_LLD_SHA256")"
rustc_bin="$(cd "$CONCORD_DIR" && rustup which rustc 2>/dev/null || command -v rustc)"
cargo_bin="$(cd "$CONCORD_DIR" && rustup which cargo 2>/dev/null || command -v cargo)"
RUSTC_SHA256="$(check_binary_hash rustc "$rustc_bin" "$EXPECTED_RUSTC_SHA256")"
CARGO_SHA256="$(check_binary_hash cargo "$cargo_bin" "$EXPECTED_CARGO_SHA256")"
echo "tsnet packaging pin: $TSNET_SHA256 (verified by swap-and-sign.sh; no runtime pin on Android)"

# Inherited rustflags would change the build invisibly; the flags
# this script sets below are the whole set. A cargo config in
# $CARGO_HOME/$HOME can still redirect sources or the linker, so its
# presence is warned about and its hash recorded in the build record.
if [ -n "${RUSTFLAGS:-}${CARGO_ENCODED_RUSTFLAGS:-}${CARGO_BUILD_RUSTFLAGS:-}" ]; then
  echo "warning: ignoring inherited RUSTFLAGS/CARGO_*_RUSTFLAGS for this build" >&2
fi
unset RUSTFLAGS CARGO_ENCODED_RUSTFLAGS CARGO_BUILD_RUSTFLAGS
CARGO_HOME_CONFIG_SHA256="none"
for cargo_config in "${CARGO_HOME:-$HOME/.cargo}/config.toml" "${CARGO_HOME:-$HOME/.cargo}/config"; do
  if [ -f "$cargo_config" ]; then
    CARGO_HOME_CONFIG_SHA256="$(sha256_of "$cargo_config")"
    echo "warning: $cargo_config exists and can redirect the build; its sha256 is recorded" >&2
    break
  fi
done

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
# Paths with spaces: cargo splits *_RUSTFLAGS on plain whitespace and
# does not honour shell quoting, so quoted flags break the build (seen
# in testing). With no spaces, pass flags unquoted as before; with
# spaces, pass rustflags as a TOML array via --config (exact strings),
# and shell-quote CFLAGS/bindgen args (cc/bindgen split shell-style).
qflag() { printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; }
REMAP_FLAGS=(
  "--remap-path-prefix=$CONCORD_DIR=concord"
  "--remap-path-prefix=$ROOT_DIR=."
  "--remap-path-prefix=$HOME/.cargo=.cargo"
  "--remap-path-prefix=$HOME/.rustup=.rustup"
  "--remap-path-prefix=$NDK=.ndk"
  "--remap-path-prefix=$HOME=~"
)
CARGO_CONFIG_ARGS=()
case "$CONCORD_DIR$ROOT_DIR$NDK$HOME" in
  *" "*)
    toml_escape() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'; }
    rustflags_toml=""
    for flag in "${REMAP_FLAGS[@]}"; do
      rustflags_toml="$rustflags_toml\"$(toml_escape "$flag")\","
    done
    CARGO_CONFIG_ARGS=(--config "target.aarch64-linux-android.rustflags=[${rustflags_toml%,}]")
    unset CARGO_TARGET_AARCH64_LINUX_ANDROID_RUSTFLAGS
    echo "note: build path contains spaces; rustflags passed via --config" >&2
    ;;
  *)
    export CARGO_TARGET_AARCH64_LINUX_ANDROID_RUSTFLAGS="${REMAP_FLAGS[*]}"
    ;;
esac
# Only quote when a path actually contains spaces: with plain paths the
# unquoted form is the proven one, and a splitter that does not strip
# quotes would pass them through to clang literally.
case "$CONCORD_DIR$NDK$HOME" in
  *" "*)
    export CFLAGS_aarch64_linux_android="-DNDEBUG $(qflag "-ffile-prefix-map=$CONCORD_DIR=concord") $(qflag "-ffile-prefix-map=$HOME/.cargo=.cargo") $(qflag "-ffile-prefix-map=$NDK=.ndk") $(qflag "-ffile-prefix-map=$HOME=~")"
    ;;
  *)
    export CFLAGS_aarch64_linux_android="-DNDEBUG -ffile-prefix-map=$CONCORD_DIR=concord -ffile-prefix-map=$HOME/.cargo=.cargo -ffile-prefix-map=$NDK=.ndk -ffile-prefix-map=$HOME=~"
    ;;
esac
export CXXFLAGS_aarch64_linux_android="$CFLAGS_aarch64_linux_android"

# CMake toolchain file shipped next to this script; it reads
# $ENV{ANDROID_NDK_HOME}, so nothing machine-specific is written into the
# repository (the old script overwrote it with an absolute NDK path).
export CMAKE_TOOLCHAIN_FILE_aarch64_linux_android="$SCRIPT_DIR/android.toolchain.cmake"
[ -f "$CMAKE_TOOLCHAIN_FILE_aarch64_linux_android" ] \
  || fail "missing $CMAKE_TOOLCHAIN_FILE_aarch64_linux_android"
case "$NDK" in
  *" "*) export BINDGEN_EXTRA_CLANG_ARGS_aarch64_linux_android="$(qflag "--sysroot=$NDK/toolchains/llvm/prebuilt/$HOST_TAG/sysroot") --target=aarch64-linux-android24" ;;
  *) export BINDGEN_EXTRA_CLANG_ARGS_aarch64_linux_android="--sysroot=$NDK/toolchains/llvm/prebuilt/$HOST_TAG/sysroot --target=aarch64-linux-android24" ;;
esac

if [ "$TSNET_RUNTIME_PIN" = 1 ]; then
  echo "warning: --tsnet-runtime-pin exports CONCORD_TSNET_SHA256; on Android this" >&2
  echo "         breaks loading the APK-bundled tsnet library (see header)." >&2
  export CONCORD_TSNET_SHA256="$TSNET_SHA256"
else
  # Make sure a stray caller value cannot silently become a runtime pin.
  unset CONCORD_TSNET_SHA256 CONCORD_TSNET_REQUIRED CONCORD_DIST_RELEASE
fi

cd "$CONCORD_DIR"
time cargo build --release --locked -j "$JOBS" "${CARGO_CONFIG_ARGS[@]}" -p concord-android --target aarch64-linux-android

LIB="$CONCORD_DIR/target/aarch64-linux-android/release/libconcord.so"
[ -f "$LIB" ] || fail "build finished but $LIB is missing"
ls -l "$LIB"
lib_sha="$(sha256_of "$LIB")"
echo "$lib_sha  $LIB"
# Build record: swap-and-sign.sh refuses to sign a library whose hash,
# baseline commit, patch hash, or tsnet pin does not match this record
# (or an explicit --expected-lib-sha256). Keep it next to the library.
BUILD_RECORD="${LIB%.so}.build.txt"
{
  echo "flclash-nowhere build record"
  echo "version: $VERSION"
  echo "libconcord-sha256: $lib_sha"
  echo "concord-commit: $concord_head"
  echo "patch-file: $(basename "$PATCH_FILE")"
  echo "patch-sha256: ${PATCH_SHA256:-none}"
  echo "libconcord-tsnet-sha256: $TSNET_SHA256"
  echo "ndk-release: ${ndk_release:-unknown}"
  echo "ndk-revision: ${ndk_revision:-unknown}"
  echo "rustc-version: $actual_rust"
  echo "clang-sha256: $CLANG_SHA256"
  echo "ld.lld-sha256: $LLD_SHA256"
  echo "rustc-sha256: $RUSTC_SHA256"
  echo "cargo-sha256: $CARGO_SHA256"
  echo "cargo-home-config-sha256: $CARGO_HOME_CONFIG_SHA256"
  echo "source-date-epoch: $SOURCE_DATE_EPOCH"
} > "$BUILD_RECORD"
cat "$BUILD_RECORD"
echo "built libconcord.so for $VERSION (SOURCE_DATE_EPOCH=$SOURCE_DATE_EPOCH)"
