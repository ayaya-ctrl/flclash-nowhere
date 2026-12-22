#!/bin/bash
# Swap libconcord.so in the official FlClash 0.9.7 arm64 APK, zipalign, re-sign.
set -euo pipefail
cd "$(dirname "$0")"
export JAVA_HOME="$PWD/toolchain/jdk-21.0.13.1+2"
export PATH="$JAVA_HOME/bin:$PATH"
BT="$PWD/toolchain/android-16"
SRC="FlClash-0.9.7-android-arm64.apk"
LIB="../concord-097/target/aarch64-linux-android/release/libconcord.so"
OUT="FlClash-0.9.7-nowhere5-arm64.apk"
[ -f "$LIB" ] || { echo "missing $LIB"; exit 1; }

# ABI check: exports must cover the official set, NEEDED only system libs.
NDKREADELF="$PWD/toolchain/android-ndk-r28c/toolchains/llvm/prebuilt/linux-x86_64/bin/llvm-readelf"
"$NDKREADELF" --dyn-symbols -W "$LIB" | awk '$4=="FUNC" && $7!="UND" {print $8}' | sort > /tmp/ours.exports
"$NDKREADELF" --dyn-symbols -W official-097/lib/arm64-v8a/libconcord.so | awk '$4=="FUNC" && $7!="UND" {print $8}' | sort > /tmp/official.exports
echo "== exports ours =="; cat /tmp/ours.exports
echo "== exports diff (official vs ours) =="; diff /tmp/official.exports /tmp/ours.exports || true
echo "== NEEDED ours =="; "$NDKREADELF" -d "$LIB" | grep NEEDED
file "$LIB"; ls -l "$LIB"

rm -rf swap && mkdir -p swap/lib/arm64-v8a
cp "$LIB" swap/lib/arm64-v8a/libconcord.so
cp "$SRC" unsigned.apk
# Remove old signature block entries, then replace the library.
zip -d unsigned.apk "META-INF/*.SF" "META-INF/*.RSA" "META-INF/*.DSA" "META-INF/*.EC" "META-INF/MANIFEST.MF" >/dev/null || true
(cd swap && zip -q ../unsigned.apk lib/arm64-v8a/libconcord.so)
"$BT/zipalign" -f -p 4 unsigned.apk aligned.apk
PASS="${KEYSTORE_PASSWORD:?set KEYSTORE_PASSWORD}"
"$BT/apksigner" sign --ks "${KEYSTORE_PATH:?set KEYSTORE_PATH}" --ks-key-alias flclash-nowhere \
  --ks-pass "pass:$PASS" --key-pass "pass:$PASS" \
  --v1-signing-enabled false --v2-signing-enabled true --v3-signing-enabled true \
  --out "$OUT" aligned.apk
"$BT/apksigner" verify --verbose "$OUT"
"$BT/aapt2" dump badging "$OUT" | head -3
ls -l "$OUT"; sha256sum "$OUT"
rm -f unsigned.apk aligned.apk
