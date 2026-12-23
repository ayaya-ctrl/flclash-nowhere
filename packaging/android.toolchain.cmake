# Android CMake toolchain for the arm64 libconcord.so build.
# Reads the NDK location from the environment; build-libconcord.sh exports
# ANDROID_NDK_HOME. (CMake variable syntax ${ANDROID_NDK_HOME} would not
# see the environment; $ENV{...} is required.)
set(ANDROID_ABI "arm64-v8a")
set(ANDROID_PLATFORM "android-24")
include("$ENV{ANDROID_NDK_HOME}/build/cmake/android.toolchain.cmake")
