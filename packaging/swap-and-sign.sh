#!/bin/bash
# Swap libconcord.so in the official FlClash arm64 APK, zipalign, re-sign.
#
# Defaults reproduce the nowhere7 release package in this repository's
# layout:
#   KEYSTORE_PASSWORD=... packaging/swap-and-sign.sh \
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
#     entry except lib/arm64-v8a/libconcord.so is byte-identical (CRC);
#   * optionally, the signer certificate SHA-256 fingerprint.
#
# The keystore password is read by apksigner from the environment or a
# file (env:/file:), never placed on its command line. The key alias is
# "flclash-nowhere" by default (--alias / KEY_ALIAS).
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

VERSION="${NOWHERE_VERSION:-nowhere7}"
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
RELEASE_RECORD="${RELEASE_RECORD:-}"
export SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-315532800}"

usage() {
  cat <<'EOF'
Usage: swap-and-sign.sh [options]
  --version <nowhereN>        release label (default: nowhere7)
  --flclash-version <x.y.z>   official FlClash version (default: 0.9.7)
  --concord-dir <dir>         patched Concord tree (default: ../concord-097)
  --official-apk <path>       official arm64 APK (default: ./FlClash-0.9.7-android-arm64.apk)
  --lib <path>                built libconcord.so (default: <concord>/target/.../libconcord.so)
  --out <path>                output APK (default: ./FlClash-0.9.7-nowhere7-arm64.apk)
  --keystore <path>           signing keystore (default: ./flclash-nowhere.keystore, env KEYSTORE_PATH)
  --alias <name>              key alias (default: flclash-nowhere, env KEY_ALIAS)
  --ndk <dir>                 NDK for llvm-readelf (default: env ANDROID_NDK_HOME or ./toolchain/android-ndk-r28c)
  --build-tools <dir>         dir with zipalign/apksigner/aapt2 (default: env ANDROID_BUILD_TOOLS or ./toolchain/android-16)
  --expected-official-sha256 <hex>  pinned official APK digest
  --expected-tsnet-sha256 <hex>     pinned official libconcord_tsnet.so digest
  --expected-cert-sha256 <hex>      assert signer certificate fingerprint
  --expected-version-code <n>       assert badging versionCode
  --allow-unpinned            warn instead of failing on official/tsnet hash mismatch
  --release-record <path>     release record file (default: <out>.release.txt)
Password: set KEYSTORE_PASSWORD (and optionally KEY_PASSWORD if different),
or KEYSTORE_PASSWORD_FILE / KEY_PASSWORD_FILE. Passed to apksigner as
env:/file: so it never appears in argv. JAVA_HOME is honoured; a JDK under
./toolchain/jdk-* next to this script is used when JAVA_HOME is unset.
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --version) VERSION="$2"; shift 2 ;;
    --flclash-version) FLCLASH_VERSION="$2"; shift 2 ;;
    --concord-dir) CONCORD_DIR="$2"; shift 2 ;;
    --official-apk) OFFICIAL_APK="$2"; shift 2 ;;
    --lib) LIB="$2"; shift 2 ;;
    --out) OUT="$2"; shift 2 ;;
    --keystore) KEYSTORE="$2"; shift 2 ;;
    --alias) KEY_ALIAS="$2"; shift 2 ;;
    --ndk) NDK="$2"; shift 2 ;;
    --build-tools) BUILD_TOOLS="$2"; shift 2 ;;
    --expected-official-sha256) EXPECTED_OFFICIAL_SHA256="$2"; shift 2 ;;
    --expected-tsnet-sha256) EXPECTED_TSNET_SHA256="$2"; shift 2 ;;
    --expected-cert-sha256) EXPECTED_CERT_SHA256="$2"; shift 2 ;;
    --expected-version-code) EXPECTED_VERSION_CODE="$2"; shift 2 ;;
    --allow-unpinned) ALLOW_UNPINNED=1; shift ;;
    --release-record) RELEASE_RECORD="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

fail() { echo "error: $*" >&2; exit 1; }
pin_check() { # name actual expected
  if [ "$2" != "$3" ]; then
    if [ "$ALLOW_UNPINNED" = 1 ]; then
      echo "warning: $1 SHA-256 is $2, expected $3 (--allow-unpinned)" >&2
    else
      fail "$1 SHA-256 is $2, expected $3 (wrong baseline? see upgrade checklist in header)"
    fi
  fi
}
sha256_of() { sha256sum "$1" | awk '{print $1}'; }

[ -n "$LIB" ] || LIB="$CONCORD_DIR/target/aarch64-linux-android/release/libconcord.so"
[ -f "$OFFICIAL_APK" ] || fail "official APK not found: $OFFICIAL_APK"
[ -f "$LIB" ] || fail "libconcord.so not found: $LIB (run build-libconcord.sh first)"
[ -f "$KEYSTORE" ] || fail "keystore not found: $KEYSTORE"
command -v zip >/dev/null || fail "zip not on PATH"
command -v unzip >/dev/null || fail "unzip not on PATH"
command -v python3 >/dev/null || fail "python3 not on PATH (used for entry comparison)"
for tool in zipalign apksigner aapt2; do
  [ -x "$BUILD_TOOLS/$tool" ] || fail "$tool not found in build-tools dir: $BUILD_TOOLS"
done
case "$(uname -s)-$(uname -m)" in
  Linux-x86_64)  HOST_TAG="linux-x86_64" ;;
  Darwin-x86_64) HOST_TAG="darwin-x86_64" ;;
  Darwin-arm64)  HOST_TAG="darwin-arm64" ;;
  *) fail "unsupported build host: $(uname -s)-$(uname -m)" ;;
esac
READELF="$NDK/toolchains/llvm/prebuilt/$HOST_TAG/bin/llvm-readelf"
[ -x "$READELF" ] || fail "llvm-readelf not found: $READELF"

if [ -z "${JAVA_HOME:-}" ]; then
  for jdk in "$SCRIPT_DIR"/toolchain/jdk-*; do
    [ -x "$jdk/bin/java" ] && JAVA_HOME="$jdk" && break
  done
fi
[ -n "${JAVA_HOME:-}" ] && export JAVA_HOME PATH="$JAVA_HOME/bin:$PATH"

# Password source: env: or file:, never argv. A password file is loaded
# into the environment first: apksigner consumes file: sources line by
# line, so passing the same one-line file for both store and key password
# would run out of lines, while env: can be read twice.
if [ -n "${KEYSTORE_PASSWORD_FILE:-}" ]; then
  [ -f "$KEYSTORE_PASSWORD_FILE" ] || fail "password file not found: $KEYSTORE_PASSWORD_FILE"
  KEYSTORE_PASSWORD="$(cat "$KEYSTORE_PASSWORD_FILE")"
  export KEYSTORE_PASSWORD
fi
if [ -n "${KEY_PASSWORD_FILE:-}" ]; then
  [ -f "$KEY_PASSWORD_FILE" ] || fail "password file not found: $KEY_PASSWORD_FILE"
  KEY_PASSWORD="$(cat "$KEY_PASSWORD_FILE")"
  export KEY_PASSWORD
fi
[ -n "${KEYSTORE_PASSWORD:-}" ] || fail "set KEYSTORE_PASSWORD or KEYSTORE_PASSWORD_FILE"
KS_PASS="env:KEYSTORE_PASSWORD"
if [ -n "${KEY_PASSWORD:-}" ]; then
  KEY_PASS="env:KEY_PASSWORD"
else
  KEY_PASS="$KS_PASS"
fi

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
lib_sha="$(sha256_of "$LIB")"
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
echo "NEEDED: $(echo "$needed" | tr '\n' ' ')"
for dep in $needed; do
  case "$dep" in
    liblog.so|libdl.so|libm.so|libc.so) ;;
    *) fail "unexpected NEEDED library: $dep" ;;
  esac
done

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
"$BUILD_TOOLS/apksigner" sign --ks "$KEYSTORE" --ks-key-alias "$KEY_ALIAS" \
  --ks-pass "$KS_PASS" --key-pass "$KEY_PASS" \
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

# Entry list and contents: identical to official except libconcord.so.
python3 - "$OFFICIAL_APK" "$WORK/signed.apk" <<'PYEOF'
import sys, zipfile
official = zipfile.ZipFile(sys.argv[1])
signed = zipfile.ZipFile(sys.argv[2])
o = {i.filename: i for i in official.infolist()}
s = {i.filename: i for i in signed.infolist()}
if set(o) != set(s):
    sys.exit(f"entry list differs: only-official={sorted(set(o)-set(s))} "
             f"only-signed={sorted(set(s)-set(o))}")
changed = [n for n in o if o[n].CRC != s[n].CRC]
if changed != ["lib/arm64-v8a/libconcord.so"]:
    sys.exit(f"entries changed besides libconcord.so: {changed}")
print(f"entry check: {len(o)} entries, only lib/arm64-v8a/libconcord.so differs")
PYEOF

# --- Publish outputs ----------------------------------------------------------
mkdir -p "$(dirname "$OUT")"
cp "$WORK/signed.apk" "$OUT"
out_sha="$(sha256_of "$OUT")"
out_size="$(stat -c %s "$OUT" 2>/dev/null || stat -f %z "$OUT")"
lib_size="$(stat -c %s "$LIB" 2>/dev/null || stat -f %z "$LIB")"
[ -n "$RELEASE_RECORD" ] || RELEASE_RECORD="${OUT%.apk}.release.txt"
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
  echo "source-date-epoch: $SOURCE_DATE_EPOCH"
} > "$RELEASE_RECORD"
cat "$RELEASE_RECORD"
echo "wrote $OUT and $RELEASE_RECORD"
