#!/bin/bash
# Build libconcord.so (arm64) from the Nowhere-patched Concord copy.
# Mirrors FlClash's official core build (xtask dist) minus tsnet/Go:
# CONCORD_PRODUCT_NAME=FlClash, NDK r28c, minSdk 24 clang, BoringSSL c++_static.
set -euo pipefail
export PATH="$HOME/.cargo/bin:$PATH"
NDK="${ANDROID_NDK_HOME}"
NDKBIN="$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin"
export ANDROID_NDK_HOME="$NDK" ANDROID_NDK_ROOT="$NDK" NDK_HOME="$NDK"
export PATH="$NDKBIN:$PATH"
export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$NDKBIN/aarch64-linux-android24-clang"
export CC_aarch64_linux_android="$NDKBIN/aarch64-linux-android24-clang"
export CXX_aarch64_linux_android="$NDKBIN/aarch64-linux-android24-clang++"
export AR_aarch64_linux_android="$NDKBIN/llvm-ar"
export RANLIB_aarch64_linux_android="$NDKBIN/llvm-ranlib"
export CFLAGS_aarch64_linux_android="-DNDEBUG"
export CXXFLAGS_aarch64_linux_android="-DNDEBUG"
export BORING_BSSL_RUST_CPPLIB="c++_static"
# Same variables FlClash's cargoCore / Concord CI set (.github/actions/android-ndk).
TOOLCHAIN_CMAKE="$PWD/packaging/android.toolchain.cmake"
printf 'set(ANDROID_ABI "arm64-v8a")\nset(ANDROID_PLATFORM "android-24")\ninclude("%s/build/cmake/android.toolchain.cmake")\n' "$NDK" > "$TOOLCHAIN_CMAKE"
export CMAKE_TOOLCHAIN_FILE_aarch64_linux_android="$TOOLCHAIN_CMAKE"
export BINDGEN_EXTRA_CLANG_ARGS_aarch64_linux_android="--sysroot=$NDK/toolchains/llvm/prebuilt/linux-x86_64/sysroot --target=aarch64-linux-android24"
export CONCORD_PRODUCT_NAME="FlClash"
export CARGO_TARGET_AARCH64_LINUX_ANDROID_RUSTFLAGS="--remap-path-prefix=concord=. --remap-path-prefix=$HOME/.cargo=.cargo"
cd "concord"
time cargo build --release --locked -j 2 -p concord-android --target aarch64-linux-android
ls -l target/aarch64-linux-android/release/libconcord.so
