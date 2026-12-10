#!/bin/bash
#
# Rebuilds the 64-bit native libraries of React Native, Hermes, fbjni and Fresco so that they
# load on devices with 16 KB memory pages, and downloads the published packages they belong to.
# `./gradlew -p upstream-16kb …` then puts the rebuilt libraries into those packages.
#
# Each library is built from its upstream tag with the NDK it was first published with. The only
# change is one linker flag, `-z max-page-size=16384`, so the machine code stays the published code.
# Don't add `-z common-page-size=16384`: with these NDKs it can end a library's RELRO range past
# the library's last page, and Android 14 and earlier refuse to load such a library.
#
# Needs git, curl, unzip, sha256sum, JDK 17, Node 18 or newer, Yarn 1, and in `ANDROID_HOME` CMake
# 3.22.1 and the NDKs at `ORIGINAL_NDK` and `GIF_NDK` below. Hermes builds its own compiler for this
# machine before it builds the library, which needs make, a C++ compiler and, on Linux, ICU's
# headers (`libicu-dev`).

set -euo pipefail

# What React Native 0.73.3, Hermes and fbjni 0.5.1 were built with. Fresco 3.1.3 used the same
# compiler in r25.
ORIGINAL_NDK="$ANDROID_HOME/ndk/25.1.8937393"
# For Fresco's GIF library, whose own NDK predates 16 KB pages.
GIF_NDK="$ANDROID_HOME/ndk/27.2.12479018"
# Google's build of NDK r25 whose `libc++_shared.so` is aligned to 16 KB. No released r25 has one.
RUNTIME_NDK_BUILD=12161346
RUNTIME_NDK_SHA256=808c4a9fca018aaf1eabc359fa157941350fabcbae4cae62ad762e81066759cd

HERE="$(cd "$(dirname "$0")" && pwd)"
SOURCES="$HERE/build/sources"
PUBLISHED="$HERE/build/published"
REBUILT="$HERE/build/rebuilt"
# React Native's file paths end up inside its libraries. The published ones were built in
# `/root/react-native`, so building there gives the same strings.
REACT_NATIVE="${REACT_NATIVE_DIR:-$SOURCES/react-native}"

rm -rf "$SOURCES" "$PUBLISHED" "$REBUILT"
mkdir -p "$SOURCES"

# Clones a GitHub repository at a tag into a folder and applies `patches/<patch>.patch`.
checkout() { # checkout <repository> <tag> <commit> <folder> [<patch>]
    git clone --quiet --depth 1 --branch "$2" "https://github.com/$1.git" "$4"
    test "$(git -C "$4" rev-parse HEAD)" = "$3"
    if [ -n "${5:-}" ]; then
        git -C "$4" apply "$HERE/patches/$5.patch"
    fi
}

# Copies the 64-bit libraries of a built AAR to `$REBUILT/<package>/<abi>/`.
collect() { # collect <aar> <package>
    for abi in arm64-v8a x86_64; do
        mkdir -p "$REBUILT/$2/$abi"
        # -DD: every AAR stores the same timestamp for its entries. Restoring it would make Gradle
        # take a rebuilt library of the same size for the one it packaged last time.
        unzip -q -j -DD "$1" "jni/$abi/*.so" -d "$REBUILT/$2/$abi"
    done
}

echo "--- Downloading the published packages"
while read -r _ path; do
    curl --fail --silent --show-error --location --retry 5 --create-dirs \
        --output "$PUBLISHED/$path" "https://repo1.maven.org/maven2/$path"
done < "$HERE/published.sha256"
(cd "$PUBLISHED" && sha256sum --check --quiet "$HERE/published.sha256")

echo "--- Building React Native and Hermes"
checkout facebook/react-native v0.73.3 53061d7b85a98f442f1b652488f9e150563d3c96 "$REACT_NATIVE" react-native
(
    cd "$REACT_NATIVE"
    yarn install --frozen-lockfile
    # --no-configure-on-demand, here and below: the CI image turns that Gradle option on, and with
    # it React Native's build can't find its code generator.
    ./gradlew --no-daemon --no-configure-on-demand -PreactNativeArchitectures=arm64-v8a,x86_64 \
        :packages:react-native:ReactAndroid:assembleDebug \
        :packages:react-native:ReactAndroid:assembleRelease \
        :packages:react-native:ReactAndroid:hermes-engine:assembleDebug \
        :packages:react-native:ReactAndroid:hermes-engine:assembleRelease
)
REACT_ANDROID="$REACT_NATIVE/packages/react-native/ReactAndroid"
collect "$REACT_ANDROID/build/outputs/aar/ReactAndroid-debug.aar" react-android-debug
collect "$REACT_ANDROID/build/outputs/aar/ReactAndroid-release.aar" react-android-release
collect "$REACT_ANDROID/hermes-engine/build/outputs/aar/hermes-engine-debug.aar" hermes-android-debug
collect "$REACT_ANDROID/hermes-engine/build/outputs/aar/hermes-engine-release.aar" hermes-android-release

echo "--- Building fbjni"
checkout facebookincubator/fbjni v0.5.1 8dc225aba6ba41983b0f1ddb73300208b00cf405 "$SOURCES/fbjni" fbjni
(cd "$SOURCES/fbjni" && ./gradlew --no-daemon --no-configure-on-demand assembleRelease)
collect "$SOURCES/fbjni/build/outputs/aar/fbjni-release.aar" fbjni

echo "--- Building Fresco's native modules"
checkout facebook/fresco v3.1.3 19c695fcc54237497fbc8a4a80c790f63668a0dd "$SOURCES/fresco" fresco
printf 'sdk.dir=%s\nndk.path=%s\n' "$ANDROID_HOME" "$ORIGINAL_NDK" > "$SOURCES/fresco/local.properties"
(
    cd "$SOURCES/fresco"
    ./gradlew --no-daemon --no-configure-on-demand \
        :imagepipeline-native:assembleRelease \
        :native-filters:assembleRelease \
        :native-imagetranscoder:assembleRelease
)
collect "$SOURCES/fresco/imagepipeline-native/build/outputs/aar/imagepipeline-native-release.aar" imagepipeline-native
collect "$SOURCES/fresco/native-filters/build/outputs/aar/native-filters-release.aar" nativeimagefilters
collect "$SOURCES/fresco/native-imagetranscoder/build/outputs/aar/native-imagetranscoder-release.aar" nativeimagetranscoder

# The editor pins Fresco's GIF module at 2.0.0. Its published library was built with NDK r16, which
# predates 16 KB pages, so this one is built with NDK r27c and its setting for them. The steps are
# the ones Fresco 2.0.0's own Gradle build runs.
echo "--- Building Fresco's GIF library"
checkout facebook/fresco v2.0.0 49f9a756549ec0077bb28fdcf30f30106fdf8c73 "$SOURCES/fresco-2.0.0"
GIF="$SOURCES/fresco-2.0.0/animated-gif"
curl --fail --silent --show-error --location --retry 5 --output "$SOURCES/giflib.tar.bz2" \
    "https://launchpad.net/ubuntu/+archive/primary/+files/giflib_5.1.4.orig.tar.bz2"
test "$(sha256sum < "$SOURCES/giflib.tar.bz2" | cut -d" " -f1)" = "df27ec3ff24671f80b29e6ab1c4971059c14ac3db95406884fc26574631ba8d5"
mkdir -p "$SOURCES/giflib" "$GIF/nativedeps/merge/giflib"
# `--no-same-owner`: run as root, tar gives the files the owner recorded in the archive, and the
# CI agent then can't delete them from its checkout.
tar --no-same-owner -xjf "$SOURCES/giflib.tar.bz2" -C "$SOURCES/giflib"
cp "$SOURCES"/giflib/giflib-5.1.4/lib/*.c "$SOURCES"/giflib/giflib-5.1.4/lib/*.h "$GIF/nativedeps/merge/giflib/"
cp "$GIF"/src/main/jni/third-party/giflib/*.mk "$GIF/nativedeps/merge/giflib/"
"$GIF_NDK/ndk-build" \
    NDK_PROJECT_PATH=null \
    NDK_APPLICATION_MK=../Application.mk \
    NDK_OUT="$SOURCES/gifimage/obj" \
    NDK_LIBS_OUT="$SOURCES/gifimage/libs" \
    APP_SUPPORT_FLEXIBLE_PAGE_SIZES=true \
    -C "$GIF/src/main/jni/gifimage" \
    --jobs 4
for abi in arm64-v8a x86_64; do
    mkdir -p "$REBUILT/animated-gif/$abi"
    cp "$SOURCES/gifimage/libs/$abi/libgifimage.so" "$REBUILT/animated-gif/$abi/"
done

# `libc++_shared.so` ships prebuilt in the NDK and can't be rebuilt, so it comes from Google's
# 16 KB build of r25, stripped the way the Android Gradle plugin strips it. A newer NDK's is
# aligned too, but Google recommends running code with the C++ runtime of the NDK that built it.
# React Native's package carries its own copies of it and of `libfbjni.so`; they get the same files
# as fbjni's package, so the app ends up with the same library whichever package it takes it from.
echo "--- Adding libc++_shared.so and libfbjni.so"
curl --fail --silent --show-error --location --retry 5 --output "$SOURCES/runtime-ndk.zip" \
    "https://ci.android.com/builds/submitted/$RUNTIME_NDK_BUILD/linux/latest/raw/android-ndk-$RUNTIME_NDK_BUILD-linux-x86_64.zip"
test "$(sha256sum < "$SOURCES/runtime-ndk.zip" | cut -d" " -f1)" = "$RUNTIME_NDK_SHA256"
for target in arm64-v8a:aarch64-linux-android x86_64:x86_64-linux-android; do
    abi="${target%%:*}"
    triple="${target##*:}"
    mkdir -p "$SOURCES/runtime/$abi"
    unzip -q -j "$SOURCES/runtime-ndk.zip" "*/sysroot/usr/lib/$triple/libc++_shared.so" -d "$SOURCES/runtime/$abi"
    for package in fbjni react-android-debug react-android-release; do
        "$ORIGINAL_NDK"/toolchains/llvm/prebuilt/*/bin/llvm-strip --strip-unneeded \
            -o "$REBUILT/$package/$abi/libc++_shared.so" "$SOURCES/runtime/$abi/libc++_shared.so"
    done
    for package in react-android-debug react-android-release; do
        cp "$REBUILT/fbjni/$abi/libfbjni.so" "$REBUILT/$package/$abi/libfbjni.so"
    done
done
