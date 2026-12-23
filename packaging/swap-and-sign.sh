#!/bin/bash
# Swap libconcord.so in the official FlClash arm64 APK, zipalign, re-sign.
#
# Defaults reproduce the nowhere9 release package in this repository's
# layout. Keep the password in a 600-permission file, never on the
# command line or in shell history:
#   KEYSTORE_PASSWORD_FILE=$HOME/.config/flclash-nowhere/keystore-password \
#     packaging/swap-and-sign.sh \
#     --expected-cert-sha256 d514eea48cbe056ac2339b6558037f14e47df9f7f06eca15cdcabfcc81814b6a
# Everything is parameterised for the next rebase; see --help.
#
# What is asserted (any failure aborts, nothing is signed):
#   * official APK SHA-256 equals the pinned 0.9.7 release digest;
#   * the official libconcord_tsnet.so inside it equals its pinned SHA-256
#     (the tsnet library is kept byte-for-byte; upgrade checklist below);
#   * the new libconcord.so exports cover the official export set and its
#     NEEDED entries are system libraries only;
#   * badging: package, versionName, versionCode, minSdk, native-code;
#   * after signing, the entry list matches the official APK and every
#     entry except lib/arm64-v8a/libconcord.so is byte-identical
#     (per-entry SHA-256 of the decompressed contents, not just CRC);
#   * the library being signed is the one the build produced: its
#     SHA-256 must match the build record build-libconcord.sh wrote
#     next to it (libconcord.build.txt), an explicit
#     --expected-lib-sha256, or a previous release record passed with
#     --release-record-in, and the build record's version must equal
#     the --version being signed. This catches signing a stale or
#     wrong library by accident; it is not provenance. The build
#     record is unsigned plain text, so anyone who can write the
#     record (and holds the keystore) can sign an arbitrary .so --
#     the checks make that a deliberate act, not an accident, and
#     --allow-unpinned downgrades them to warnings for experiments;
#   * the Concord tree is at the pinned baseline commit with the
#     integration patch applied exactly and nothing else changed
#     (the changed/untracked path set equals the patch's path set),
#     and the tsnet pin recorded at build time agrees with
#     --expected-tsnet-sha256 here (the two pins cannot silently
#     contradict each other);
#   * toolchain binaries (zipalign/aapt2/apksigner.jar/llvm-readelf)
#     match the recorded linux-x86_64 hashes (observed values, see
#     build-libconcord.sh header for what that does and does not prove);
#   * optionally, the signer certificate SHA-256 fingerprint.
# The output APK and release record are never overwritten unless
# --force is given.
#
# The keystore password reaches apksigner through its environment
# (env:), never its command line, and is passed to that one process
# only: it is captured, unset from this script's environment, and
# re-supplied solely on the apksigner invocation, so zip/python3/etc.
# do not inherit it. The key alias is "flclash-nowhere" by default
# (--alias / KEY_ALIAS).
#
# Reproducibility: SOURCE_DATE_EPOCH (default: zip epoch) fixes the swapped
# entry's timestamp, zip -X strips extra fields, and a release record with
# sizes/hashes is written next to the APK. The library entry stays deflate
# compressed like every official .so (extractNativeLibs=true); do not use
# zip -0/stored.
#
# Upgrade checklist (new FlClash/Concord baseline):
#   1. Update the official APK, its pinned SHA-256 (--expected-official-sha256)
#      and the expected badging values.
#   2. Recompute the tsnet pin from the new official APK and pass
#      --expected-tsnet-sha256; never reuse the old tsnet library with a new
#      core (C ABI has no version handshake beyond cts_abi_version, and the
#      core and tsnet must come from the same official release).
#   3. Rebuild libconcord.so from the matching Concord submodule commit.
#   4. Bump --version nowhereN and re-run; check the release record.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(dirname "$SCRIPT_DIR")"

VERSION="${NOWHERE_VERSION:-nowhere9}"
FLCLASH_VERSION="${FLCLASH_VERSION:-0.9.7}"
CONCORD_DIR="${CONCORD_DIR:-$ROOT_DIR/concord-097}"
OFFICIAL_APK="${OFFICIAL_APK:-$SCRIPT_DIR/FlClash-$FLCLASH_VERSION-android-arm64.apk}"
LIB="${LIBCONCORD:-}"
OUT="${OUT_APK:-$SCRIPT_DIR/FlClash-$FLCLASH_VERSION-$VERSION-arm64.apk}"
KEYSTORE="${KEYSTORE_PATH:-$SCRIPT_DIR/flclash-nowhere.keystore}"
KEY_ALIAS="${KEY_ALIAS:-flclash-nowhere}"
NDK="${ANDROID_NDK_HOME:-$SCRIPT_DIR/toolchain/android-ndk-r28c}"
BUILD_TOOLS="${ANDROID_BUILD_TOOLS:-$SCRIPT_DIR/toolchain/android-16}"
EXPECTED_OFFICIAL_SHA256="${EXPECTED_OFFICIAL_SHA256:-691d481b8d6737070501470db54590cee123d3730170466b35f1615f61a8d5ce}"
EXPECTED_TSNET_SHA256="${EXPECTED_TSNET_SHA256:-8fc72e13664da287fad68747ccacec9e9f5a172776429c6edaa9ea623f6b9a24}"
EXPECTED_CERT_SHA256="${EXPECTED_CERT_SHA256:-}"
EXPECTED_PACKAGE="${EXPECTED_PACKAGE:-com.follow.clash}"
EXPECTED_VERSION_CODE="${EXPECTED_VERSION_CODE:-2026124018}"
EXPECTED_MIN_SDK="${EXPECTED_MIN_SDK:-24}"
ALLOW_UNPINNED=0
CHECK_SOURCE_ONLY=0
ALLOW_TOOLCHAIN_MISMATCH=0
FORCE=0
EXPECTED_LIB_SHA256="${EXPECTED_LIB_SHA256:-}"
RELEASE_RECORD_IN="${RELEASE_RECORD_IN:-}"
EXPECTED_CONCORD_COMMIT="${EXPECTED_CONCORD_COMMIT:-75f4014f32e149732979cf167485820199263400}"
PATCH_FILE="${PATCH_FILE:-}"
# Observed linux-x86_64 toolchain binary hashes (see header).
EXPECTED_ZIPALIGN_SHA256="${EXPECTED_ZIPALIGN_SHA256:-c5f559e946de5a9e7d58792181db20383b228877812136bc469d97ae00a43b0a}"
EXPECTED_AAPT2_SHA256="${EXPECTED_AAPT2_SHA256:-1a6a396b9cd071f7040071fdd108718cb98c3c9f4960044f373b288993d19eb7}"
EXPECTED_APKSIGNER_JAR_SHA256="${EXPECTED_APKSIGNER_JAR_SHA256:-3716d9311e55d2b0918a2fd9d54ba9e406c5f6abeea700b287f11259bc163dec}"
EXPECTED_READELF_SHA256="${EXPECTED_READELF_SHA256:-2a28d786027488ebd0e260efe59d15c5dedb939eacbae34a6a9065a3a2f6d054}"
RELEASE_RECORD="${RELEASE_RECORD:-}"
export SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-315532800}"

usage() {
  cat <<'EOF'
Usage: swap-and-sign.sh [options]
  --version <nowhereN>        release label (default: nowhere9)
  --flclash-version <x.y.z>   official FlClash version (default: 0.9.7)
  --concord-dir <dir>         patched Concord tree (default: ../concord-097)
  --official-apk <path>       official arm64 APK (default: ./FlClash-0.9.7-android-arm64.apk)
  --lib <path>                built libconcord.so (default: <concord>/target/.../libconcord.so)
  --out <path>                output APK (default: ./FlClash-0.9.7-nowhere9-arm64.apk)
  --keystore <path>           signing keystore (default: ./flclash-nowhere.keystore, env KEYSTORE_PATH)
  --alias <name>              key alias (default: flclash-nowhere, env KEY_ALIAS)
  --ndk <dir>                 NDK for llvm-readelf (default: env ANDROID_NDK_HOME or ./toolchain/android-ndk-r28c)
  --build-tools <dir>         dir with zipalign/apksigner/aapt2 (default: env ANDROID_BUILD_TOOLS or ./toolchain/android-16)
  --expected-official-sha256 <hex>  pinned official APK digest
  --expected-tsnet-sha256 <hex>     pinned official libconcord_tsnet.so digest
  --expected-cert-sha256 <hex>      assert signer certificate fingerprint
  --expected-version-code <n>       assert badging versionCode
  --expected-lib-sha256 <hex> assert the libconcord.so being signed
  --release-record-in <path>  previous release/build record whose
                              libconcord-sha256 the library must match
  --expected-concord-commit <sha>  Concord baseline commit (default: 75f4014...63400)
  --patch-file <path>         integration patch that must be applied exactly
                              (default: ../nowhere-concord-097.patch)
  --allow-unpinned            warn instead of failing on official/tsnet/lib
                              hash or source-identity mismatch (experiments)
  --allow-toolchain-mismatch  warn instead of failing on toolchain binary
                              hash mismatch
  --force                     overwrite --out / release record if they exist
  --check-source-only         run the source-identity and library-record
                              checks (including build-record version)
                              and exit; nothing is signed and no
                              password, keystore or build-tools needed
  --release-record <path>     release record file (default: <out>.release.txt)
Password: prefer KEYSTORE_PASSWORD_FILE (600-permission file, first line;
and KEY_PASSWORD_FILE if different) so the password stays out of shell
history. KEYSTORE_PASSWORD / KEY_PASSWORD environment variables are also
accepted. Either way the password is unset from this script's environment
and passed only to apksigner (env:), never in argv and never inherited
by other child processes. JAVA_HOME is honoured; a JDK under
./toolchain/jdk-* next to this script is used when JAVA_HOME is unset.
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
    --flclash-version) need_arg "$1" $#; FLCLASH_VERSION="$2"; shift 2 ;;
    --concord-dir) need_arg "$1" $#; CONCORD_DIR="$2"; shift 2 ;;
    --official-apk) need_arg "$1" $#; OFFICIAL_APK="$2"; shift 2 ;;
    --lib) need_arg "$1" $#; LIB="$2"; shift 2 ;;
    --out) need_arg "$1" $#; OUT="$2"; shift 2 ;;
    --keystore) need_arg "$1" $#; KEYSTORE="$2"; shift 2 ;;
    --alias) need_arg "$1" $#; KEY_ALIAS="$2"; shift 2 ;;
    --ndk) need_arg "$1" $#; NDK="$2"; shift 2 ;;
    --build-tools) need_arg "$1" $#; BUILD_TOOLS="$2"; shift 2 ;;
    --expected-official-sha256) need_arg "$1" $#; EXPECTED_OFFICIAL_SHA256="$2"; shift 2 ;;
    --expected-tsnet-sha256) need_arg "$1" $#; EXPECTED_TSNET_SHA256="$2"; shift 2 ;;
    --expected-cert-sha256) need_arg "$1" $#; EXPECTED_CERT_SHA256="$2"; shift 2 ;;
    --expected-version-code) need_arg "$1" $#; EXPECTED_VERSION_CODE="$2"; shift 2 ;;
    --expected-lib-sha256) need_arg "$1" $#; EXPECTED_LIB_SHA256="$2"; shift 2 ;;
    --release-record-in) need_arg "$1" $#; RELEASE_RECORD_IN="$2"; shift 2 ;;
    --expected-concord-commit) need_arg "$1" $#; EXPECTED_CONCORD_COMMIT="$2"; shift 2 ;;
    --patch-file) need_arg "$1" $#; PATCH_FILE="$2"; shift 2 ;;
    --allow-unpinned) ALLOW_UNPINNED=1; shift ;;
    --allow-toolchain-mismatch) ALLOW_TOOLCHAIN_MISMATCH=1; shift ;;
    --force) FORCE=1; shift ;;
    --check-source-only) CHECK_SOURCE_ONLY=1; shift ;;
    --release-record) need_arg "$1" $#; RELEASE_RECORD="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

fail() { echo "error: $*" >&2; exit 1; }
pin_check() { # name actual expected
  if [ "$2" != "$3" ]; then
    if [ "$ALLOW_UNPINNED" = 1 ]; then
      echo "warning: $1 is $2, expected $3 (--allow-unpinned)" >&2
    else
      fail "$1 is $2, expected $3 (wrong baseline? see upgrade checklist in header)"
    fi
  fi
}
sha256_of() { sha256sum "$1" | awk '{print $1}'; }
record_value() { # file key -> value of first "key: value" line, or empty
  sed -n "s/^$2: *//p" "$1" 2>/dev/null | head -1 | tr -d '\r'
}
check_binary_hash() { # name path expected
  local actual
  actual="$(sha256_of "$2")"
  echo "toolchain binary: $1 sha256 $actual" >&2
  if [ "$3" = none ]; then
    echo "warning: $1 hash check skipped (expected=none)" >&2
  elif [ "$(uname -s)-$(uname -m)" != Linux-x86_64 ]; then
    echo "note: $1 hash recorded only; pinned values are linux-x86_64" >&2
  elif [ "$actual" != "$3" ]; then
    if [ "$ALLOW_TOOLCHAIN_MISMATCH" = 1 ]; then
      echo "warning: $1 binary SHA-256 is $actual, expected $3 (--allow-toolchain-mismatch)" >&2
    else
      fail "$1 binary SHA-256 is $actual, expected $3 (toolchain changed?)"
    fi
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

[ -n "$LIB" ] || LIB="$CONCORD_DIR/target/aarch64-linux-android/release/libconcord.so"
[ -f "$LIB" ] || fail "libconcord.so not found: $LIB (run build-libconcord.sh first)"
command -v python3 >/dev/null || fail "python3 not on PATH (used for entry comparison and the tree check)"
if [ "$CHECK_SOURCE_ONLY" != 1 ]; then
  [ -f "$OFFICIAL_APK" ] || fail "official APK not found: $OFFICIAL_APK"
  [ -f "$KEYSTORE" ] || fail "keystore not found: $KEYSTORE"
  command -v zip >/dev/null || fail "zip not on PATH"
  command -v unzip >/dev/null || fail "unzip not on PATH"
  for tool in zipalign apksigner aapt2; do
    [ -x "$BUILD_TOOLS/$tool" ] || fail "$tool not found in build-tools dir: $BUILD_TOOLS"
  done
fi
case "$(uname -s)-$(uname -m)" in
  Linux-x86_64)  HOST_TAG="linux-x86_64" ;;
  Darwin-x86_64) HOST_TAG="darwin-x86_64" ;;
  Darwin-arm64)  HOST_TAG="darwin-arm64" ;;
  *) fail "unsupported build host: $(uname -s)-$(uname -m)" ;;
esac
READELF="$NDK/toolchains/llvm/prebuilt/$HOST_TAG/bin/llvm-readelf"
[ "$CHECK_SOURCE_ONLY" = 1 ] || [ -x "$READELF" ] || fail "llvm-readelf not found: $READELF"

if [ -z "${JAVA_HOME:-}" ]; then
  for jdk in "$SCRIPT_DIR"/toolchain/jdk-*; do
    [ -x "$jdk/bin/java" ] && JAVA_HOME="$jdk" && break
  done
fi
[ -n "${JAVA_HOME:-}" ] && export JAVA_HOME PATH="$JAVA_HOME/bin:$PATH"

# Password capture: read from file (first line) or environment, then
# unset from this script's environment so no child process inherits it.
# It is re-supplied only on the apksigner invocation below (env:), so
# it never appears in argv either.
KS_PW="${KEYSTORE_PASSWORD:-}"
KEY_PW="${KEY_PASSWORD:-}"
if [ -n "${KEYSTORE_PASSWORD_FILE:-}" ]; then
  [ -f "$KEYSTORE_PASSWORD_FILE" ] || fail "password file not found: $KEYSTORE_PASSWORD_FILE"
  IFS= read -r KS_PW < "$KEYSTORE_PASSWORD_FILE" || true
  KS_PW="$(printf '%s' "$KS_PW" | tr -d '\r')"
fi
if [ -n "${KEY_PASSWORD_FILE:-}" ]; then
  [ -f "$KEY_PASSWORD_FILE" ] || fail "password file not found: $KEY_PASSWORD_FILE"
  IFS= read -r KEY_PW < "$KEY_PASSWORD_FILE" || true
  KEY_PW="$(printf '%s' "$KEY_PW" | tr -d '\r')"
fi
unset KEYSTORE_PASSWORD KEY_PASSWORD KEYSTORE_PASSWORD_FILE KEY_PASSWORD_FILE
[ "$CHECK_SOURCE_ONLY" = 1 ] || [ -n "$KS_PW" ] || fail "set KEYSTORE_PASSWORD_FILE (preferred) or KEYSTORE_PASSWORD"
[ -n "$KEY_PW" ] || KEY_PW="$KS_PW"

# --- Output must not clobber anything -------------------------------------
[ -n "$RELEASE_RECORD" ] || RELEASE_RECORD="${OUT%.apk}.release.txt"
if [ "$FORCE" != 1 ] && [ "$CHECK_SOURCE_ONLY" != 1 ]; then
  [ ! -e "$OUT" ] || fail "output already exists: $OUT (use --force to overwrite, or bump --version)"
  [ ! -e "$RELEASE_RECORD" ] || fail "release record already exists: $RELEASE_RECORD (use --force to overwrite)"
fi
for protected in "$OFFICIAL_APK" "$LIB" "$KEYSTORE"; do
  if [ -e "$protected" ] && [ "$(readlink -f "$OUT" 2>/dev/null || echo "$OUT")" = "$(readlink -f "$protected")" ]; then
    fail "--out must not overwrite its own input: $protected"
  fi
done

# --- Source identity: baseline commit + patch applied ----------------------
[ -n "$PATCH_FILE" ] || PATCH_FILE="$ROOT_DIR/nowhere-concord-097.patch"
case "$PATCH_FILE" in
  /*) ;;
  *) PATCH_FILE="$PWD/$PATCH_FILE" ;;
esac
PATCH_SHA256=""
CONCORD_HEAD="unknown"
if git -C "$CONCORD_DIR" rev-parse --git-dir >/dev/null 2>&1; then
  CONCORD_HEAD="$(git -C "$CONCORD_DIR" rev-parse HEAD)"
  if [ "$CONCORD_HEAD" != "$EXPECTED_CONCORD_COMMIT" ]; then
    pin_check "Concord HEAD commit" "$CONCORD_HEAD" "$EXPECTED_CONCORD_COMMIT"
  fi
  echo "source: Concord HEAD $CONCORD_HEAD"
else
  if [ "$ALLOW_UNPINNED" = 1 ]; then
    echo "warning: $CONCORD_DIR is not a git checkout; baseline commit unverified (--allow-unpinned)" >&2
  else
    fail "Concord tree at $CONCORD_DIR is not a git checkout; cannot verify baseline commit $EXPECTED_CONCORD_COMMIT"
  fi
fi
if [ -f "$PATCH_FILE" ]; then
  PATCH_SHA256="$(sha256_of "$PATCH_FILE")"
  if git -C "$CONCORD_DIR" apply --reverse --check "$PATCH_FILE" 2>/dev/null; then
    echo "source: patch $(basename "$PATCH_FILE") applied exactly (sha256 $PATCH_SHA256)"
    if ! verify_tree_matches_patch "$CONCORD_DIR" "$PATCH_FILE"; then
      if [ "$ALLOW_UNPINNED" = 1 ]; then
        echo "warning: Concord tree is not exactly baseline + patch (--allow-unpinned)" >&2
      else
        fail "Concord tree is not exactly baseline + patch (see above; refusing to sign)"
      fi
    fi
  elif [ "$ALLOW_UNPINNED" = 1 ]; then
    echo "warning: patch $PATCH_FILE is not applied exactly to $CONCORD_DIR (--allow-unpinned)" >&2
  else
    fail "patch $PATCH_FILE is not applied exactly to $CONCORD_DIR (reverse-check failed; refusing to sign a library from an unverified tree)"
  fi
else
  echo "warning: patch file not found: $PATCH_FILE; checking marker files only" >&2
  for marker in crates/proxy/src/nowhere/mod.rs crates/config/src/ajson/mod.rs \
                crates/config/src/proxy/parse/nowhere.rs; do
    [ -f "$CONCORD_DIR/$marker" ] || fail "patch marker missing: $CONCORD_DIR/$marker (patch not applied?)"
  done
fi

# --- Library identity: must match build/release record ---------------------
lib_sha="$(sha256_of "$LIB")"
BUILD_RECORD="${LIB%.so}.build.txt"
lib_identity_checked=0
if [ -n "$EXPECTED_LIB_SHA256" ]; then
  pin_check "libconcord.so (vs --expected-lib-sha256)" "$lib_sha" "$EXPECTED_LIB_SHA256"
  lib_identity_checked=1
fi
for record in "$RELEASE_RECORD_IN" "$BUILD_RECORD"; do
  [ -n "$record" ] && [ -f "$record" ] || continue
  rec_lib="$(record_value "$record" libconcord-sha256)"
  if [ -n "$rec_lib" ]; then
    pin_check "libconcord.so (vs $(basename "$record"))" "$lib_sha" "$rec_lib"
    lib_identity_checked=1
    echo "library identity: matches $(basename "$record")"
  fi
  rec_commit="$(record_value "$record" concord-commit)"
  if [ -n "$rec_commit" ] && [ "$rec_commit" != "$EXPECTED_CONCORD_COMMIT" ]; then
    pin_check "build record concord-commit" "$rec_commit" "$EXPECTED_CONCORD_COMMIT"
  fi
  rec_patch="$(record_value "$record" patch-sha256)"
  if [ -n "$rec_patch" ] && [ "$rec_patch" != none ] && [ -n "$PATCH_SHA256" ] \
     && [ "$rec_patch" != "$PATCH_SHA256" ]; then
    pin_check "build record patch-sha256" "$rec_patch" "$PATCH_SHA256"
  fi
  # The tsnet pin recorded at build time and the pin asserted here are
  # two parameters for the same library; they must not contradict.
  rec_tsnet="$(record_value "$record" libconcord-tsnet-sha256)"
  if [ -n "$rec_tsnet" ] && [ "$rec_tsnet" != "$EXPECTED_TSNET_SHA256" ]; then
    pin_check "tsnet pin (build record vs --expected-tsnet-sha256)" \
      "$rec_tsnet" "$EXPECTED_TSNET_SHA256"
  fi
  # A library built and recorded as one release must not be signed
  # under another release's label. A previous release record passed
  # with --release-record-in may legitimately name an older label
  # (repackaging the same library), so only the build record next
  # to the library is held to the target version.
  rec_version="$(record_value "$record" version)"
  if [ -n "$rec_version" ] && [ "$rec_version" != "$VERSION" ]; then
    if [ "$record" = "$BUILD_RECORD" ]; then
      pin_check "build record version" "$rec_version" "$VERSION"
    else
      echo "warning: $(basename "$record") is for $rec_version, signing as $VERSION" >&2
    fi
  fi
done
if [ "$lib_identity_checked" != 1 ]; then
  if [ "$ALLOW_UNPINNED" = 1 ]; then
    echo "warning: libconcord.so identity unchecked (no build record, --expected-lib-sha256, or --release-record-in) (--allow-unpinned)" >&2
  else
    fail "libconcord.so identity unchecked: no build record at $BUILD_RECORD and no --expected-lib-sha256/--release-record-in; refusing to sign an unverified library (rebuild with build-libconcord.sh)"
  fi
fi

if [ "$CHECK_SOURCE_ONLY" = 1 ]; then
  echo "source and library-record checks passed for $VERSION (nothing signed)"
  exit 0
fi

# --- Toolchain binary hashes ------------------------------------------------
ZIPALIGN_SHA256="$(check_binary_hash zipalign "$BUILD_TOOLS/zipalign" "$EXPECTED_ZIPALIGN_SHA256")"
AAPT2_SHA256="$(check_binary_hash aapt2 "$BUILD_TOOLS/aapt2" "$EXPECTED_AAPT2_SHA256")"
if [ -f "$BUILD_TOOLS/lib/apksigner.jar" ]; then
  APKSIGNER_JAR_SHA256="$(check_binary_hash apksigner.jar "$BUILD_TOOLS/lib/apksigner.jar" "$EXPECTED_APKSIGNER_JAR_SHA256")"
else
  APKSIGNER_JAR_SHA256="unrecorded"
  echo "warning: $BUILD_TOOLS/lib/apksigner.jar not found; apksigner hash unrecorded" >&2
fi
READELF_SHA256="$(check_binary_hash llvm-readelf "$READELF" "$EXPECTED_READELF_SHA256")"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/flclash-nowhere-swap.XXXXXXXX")"
trap 'rm -rf "$WORK"' EXIT

# --- Pins -----------------------------------------------------------------
official_sha="$(sha256_of "$OFFICIAL_APK")"
pin_check "official APK" "$official_sha" "$EXPECTED_OFFICIAL_SHA256"
unzip -p "$OFFICIAL_APK" lib/arm64-v8a/libconcord.so > "$WORK/official-libconcord.so" \
  || fail "official APK has no lib/arm64-v8a/libconcord.so"
unzip -p "$OFFICIAL_APK" lib/arm64-v8a/libconcord_tsnet.so > "$WORK/official-tsnet.so" \
  || fail "official APK has no lib/arm64-v8a/libconcord_tsnet.so"
tsnet_sha="$(sha256_of "$WORK/official-tsnet.so")"
pin_check "libconcord_tsnet.so" "$tsnet_sha" "$EXPECTED_TSNET_SHA256"
echo "official APK sha256: $official_sha"
echo "tsnet sha256 (kept): $tsnet_sha"
echo "new libconcord.so sha256: $lib_sha"

# --- ABI check --------------------------------------------------------------
exports_of() {
  "$READELF" --dyn-symbols -W "$1" \
    | awk '$4=="FUNC" && $7!="UND" {print $8}' | LC_ALL=C sort -u
}
exports_of "$LIB" > "$WORK/ours.exports"
exports_of "$WORK/official-libconcord.so" > "$WORK/official.exports"
missing="$(comm -23 "$WORK/official.exports" "$WORK/ours.exports")"
[ -z "$missing" ] || fail "new libconcord.so is missing official exports: $missing"
extra="$(comm -13 "$WORK/official.exports" "$WORK/ours.exports")"
[ -z "$extra" ] || echo "warning: new libconcord.so has extra exports: $extra" >&2
needed="$("$READELF" -d "$LIB" | sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p')"
echo "NEEDED: $(printf '%s' "$needed" | tr '\n' ' ')"
while IFS= read -r dep; do
  [ -n "$dep" ] || continue
  case "$dep" in
    liblog.so|libdl.so|libm.so|libc.so) ;;
    *) fail "unexpected NEEDED library: $dep" ;;
  esac
done <<EOF_NEEDED
$needed
EOF_NEEDED

# --- Swap -------------------------------------------------------------------
cp "$OFFICIAL_APK" "$WORK/unsigned.apk"
# Delete only signature entries that exist; zip errors are not masked.
zipinfo -1 "$WORK/unsigned.apk" > "$WORK/entries.txt"
for pattern in 'META-INF/*.SF' 'META-INF/*.RSA' 'META-INF/*.DSA' 'META-INF/*.EC' 'META-INF/MANIFEST.MF'; do
  # shellcheck disable=SC2254
  if grep -q "^${pattern//\*/.*}$" "$WORK/entries.txt"; then
    zip -d "$WORK/unsigned.apk" "$pattern" >/dev/null
  fi
done
mkdir -p "$WORK/swap/lib/arm64-v8a"
cp "$LIB" "$WORK/swap/lib/arm64-v8a/libconcord.so"
touch -d "@$SOURCE_DATE_EPOCH" "$WORK/swap/lib/arm64-v8a/libconcord.so"
(cd "$WORK/swap" && TZ=UTC zip -q -X "$WORK/unsigned.apk" lib/arm64-v8a/libconcord.so)

"$BUILD_TOOLS/zipalign" -f -p 4 "$WORK/unsigned.apk" "$WORK/aligned.apk"
KEYSTORE_PASSWORD="$KS_PW" KEY_PASSWORD="$KEY_PW" \
  "$BUILD_TOOLS/apksigner" sign --ks "$KEYSTORE" --ks-key-alias "$KEY_ALIAS" \
  --ks-pass env:KEYSTORE_PASSWORD --key-pass env:KEY_PASSWORD \
  --v1-signing-enabled false --v2-signing-enabled true --v3-signing-enabled true \
  --min-sdk-version "$EXPECTED_MIN_SDK" \
  --out "$WORK/signed.apk" "$WORK/aligned.apk"

# --- Verify -----------------------------------------------------------------
"$BUILD_TOOLS/apksigner" verify --verbose --print-certs "$WORK/signed.apk" > "$WORK/verify.txt"
cat "$WORK/verify.txt"
cert_sha="$(sed -n 's/.*certificate SHA-256 digest: *//p' "$WORK/verify.txt" | head -1 | tr -d ': ' | tr 'A-F' 'a-f')"
[ -n "$cert_sha" ] || fail "could not read signer certificate digest from apksigner output"
if [ -n "$EXPECTED_CERT_SHA256" ] && [ "$cert_sha" != "$EXPECTED_CERT_SHA256" ]; then
  fail "signer certificate SHA-256 is $cert_sha, expected $EXPECTED_CERT_SHA256"
fi

badging="$("$BUILD_TOOLS/aapt2" dump badging "$WORK/signed.apk")"
echo "$badging" | head -5
assert_badging() { # description fixed-string
  echo "$badging" | grep -qF "$2" || fail "badging assertion failed: $1 (expected: $2)"
}
assert_badging "package/version" "package: name='$EXPECTED_PACKAGE' versionCode='$EXPECTED_VERSION_CODE' versionName='$FLCLASH_VERSION'"
assert_badging "minSdk" "minSdkVersion:'$EXPECTED_MIN_SDK'"
assert_badging "native-code" "native-code: 'arm64-v8a'"

# Entry list and contents: per-entry SHA-256 identical to official
# except libconcord.so, whose hash must equal the verified library.
python3 - "$OFFICIAL_APK" "$WORK/signed.apk" "$lib_sha" <<'PYEOF'
import hashlib, sys, zipfile

def entry_hashes(path):
    zf = zipfile.ZipFile(path)
    infos = zf.infolist()
    names = [i.filename for i in infos]
    if len(names) != len(set(names)):
        sys.exit(f"{path}: duplicate zip entries: "
                 f"{sorted(n for n in set(names) if names.count(n) > 1)}")
    return {i.filename: hashlib.sha256(zf.read(i.filename)).hexdigest()
            for i in infos}

official = entry_hashes(sys.argv[1])
signed = entry_hashes(sys.argv[2])
if set(official) != set(signed):
    sys.exit(f"entry list differs: only-official={sorted(set(official)-set(signed))} "
             f"only-signed={sorted(set(signed)-set(official))}")
changed = [n for n in official if official[n] != signed[n]]
if changed != ["lib/arm64-v8a/libconcord.so"]:
    sys.exit(f"entries changed besides libconcord.so: {changed}")
if signed["lib/arm64-v8a/libconcord.so"] != sys.argv[3]:
    sys.exit("signed libconcord.so hash does not match the verified library")
print(f"entry check: {len(official)} entries, per-entry SHA-256 identical "
      f"except lib/arm64-v8a/libconcord.so")
PYEOF

# --- Publish outputs ----------------------------------------------------------
mkdir -p "$(dirname "$OUT")"
cp "$WORK/signed.apk" "$OUT"
out_sha="$(sha256_of "$OUT")"
out_size="$(stat -c %s "$OUT" 2>/dev/null || stat -f %z "$OUT")"
lib_size="$(stat -c %s "$LIB" 2>/dev/null || stat -f %z "$LIB")"
{
  echo "flclash-nowhere release record"
  echo "version: $VERSION"
  echo "flclash: $FLCLASH_VERSION"
  echo "apk: $(basename "$OUT")"
  echo "apk-size: $out_size"
  echo "apk-sha256: $out_sha"
  echo "libconcord-size: $lib_size"
  echo "libconcord-sha256: $lib_sha"
  echo "official-apk: $(basename "$OFFICIAL_APK")"
  echo "official-apk-sha256: $official_sha"
  echo "libconcord-tsnet-sha256: $tsnet_sha"
  echo "signer-cert-sha256: $cert_sha"
  echo "concord-commit: $CONCORD_HEAD"
  echo "patch-file: $(basename "$PATCH_FILE")"
  echo "patch-sha256: ${PATCH_SHA256:-none}"
  echo "zipalign-sha256: $ZIPALIGN_SHA256"
  echo "aapt2-sha256: $AAPT2_SHA256"
  echo "apksigner-jar-sha256: $APKSIGNER_JAR_SHA256"
  echo "llvm-readelf-sha256: $READELF_SHA256"
  echo "source-date-epoch: $SOURCE_DATE_EPOCH"
} > "$RELEASE_RECORD"
cat "$RELEASE_RECORD"
echo "wrote $OUT and $RELEASE_RECORD"
