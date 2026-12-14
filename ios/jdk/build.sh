#!/bin/bash
# The Java runtime "Build on this iPhone" uses to run vanilla's data generator and Horizon's exporters: OpenJDK 27's
# Zero VM (an interpreter: iOS lets an app generate no code) as static libraries the app links, and the classes and
# data it boots from (java.home, an exploded image).
#
#   ios/jdk/build.sh ios-device|ios-simulator <output folder>
#
# Gives <output>/static/*.a, <output>/include (jni.h) and <output>/lib (java.home). Needs macOS with Xcode, autoconf
# and a boot JDK 26 or 27 (BOOT_JDK). OpenJDK is GPLv2 with the Classpath Exception; the iOS port is OpenJDK's mobile
# project, as patches for jdk27u kept by NucleusFramework/openjdk-mobile.
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
TARGET=${1:?ios-device or ios-simulator}
mkdir -p "${2:?output folder}"
OUT=$(cd "$2" && pwd)
WORK=${WORK:-$PWD/build/jdk}
BOOT_JDK=${BOOT_JDK:?a JDK 26 or 27}

JDK_REPO=https://github.com/openjdk/jdk27u.git
JDK_TAG=jdk-27.0.1.1-ga
PATCHES=https://raw.githubusercontent.com/NucleusFramework/openjdk-mobile/3419b7a39841edbccdf58ba0a301340d76e73f6d
LIBFFI_VERSION=3.5.2
# Only for the cups headers configure insists on (openjdk/mobile's README)
SUPPORT_ZIP=https://download2.gluonhq.com/mobile/mobile-support-20250106.zip
MIN_IOS=17.0
# What vanilla's server code and the exporters need: no AWT, no tools
MODULES=${MODULES:-"java.base java.logging java.management jdk.unsupported java.xml java.sql java.transaction.xa java.naming java.security.sasl jdk.zipfs java.net.http"}
CONF=$TARGET-aarch64-zero-release

mkdir -p "$WORK"
cd "$WORK"
if [ ! -d jdk ]; then
    git clone -q --depth 1 --branch "$JDK_TAG" "$JDK_REPO" jdk
fi
# Then Vesper's own: java.home from JAVA_HOME (java-home.patch), so the app can keep Java's classes out of its bundle
cp "$HERE/java-home.patch" .
for patch in openjdk-mobile.patch inprocess.patch java-home.patch; do
    [ -f "$patch" ] || curl -sSfL -o "$patch" "$PATCHES/$patch"
    if git -C jdk apply --check "../$patch" 2> /dev/null; then
        git -C jdk apply "../$patch"
    elif ! git -C jdk apply --reverse --check "../$patch" 2> /dev/null; then
        echo "$patch doesn't apply to $JDK_TAG" >&2
        exit 1
    fi
done
if [ ! -d support ]; then
    curl -sSfL -o support.zip "$SUPPORT_ZIP"
    unzip -q -o support.zip -d support
fi
CUPS=$(dirname "$(find "$WORK/support" -path '*cups-*/cups/cups.h' | head -1)")/..

case "$TARGET" in
    ios-simulator) SDK=iphonesimulator; CLANG_TARGET=arm64-apple-ios$MIN_IOS-simulator ;;
    ios-device) SDK=iphoneos; CLANG_TARGET=arm64-apple-ios$MIN_IOS ;;
    *) echo "Unknown target $TARGET" >&2; exit 1 ;;
esac
SYSROOT=$(xcrun --sdk $SDK --show-sdk-path)

LIBFFI=$WORK/libffi-$TARGET
if [ ! -f "$LIBFFI/lib/libffi.a" ]; then
    [ -d libffi-$LIBFFI_VERSION ] || curl -sSfL https://github.com/libffi/libffi/releases/download/v$LIBFFI_VERSION/libffi-$LIBFFI_VERSION.tar.gz | tar xz
    (
        cd libffi-$LIBFFI_VERSION
        make distclean > /dev/null 2>&1 || true
        CC="xcrun --sdk $SDK clang" CFLAGS="-target $CLANG_TARGET -isysroot $SYSROOT -O2" \
            LDFLAGS="-target $CLANG_TARGET -isysroot $SYSROOT" \
            ./configure --host=aarch64-apple-darwin --prefix="$LIBFFI" --disable-shared --enable-static --disable-docs > /dev/null
        make -j"$(sysctl -n hw.ncpu)" > /dev/null
        make install > /dev/null
    )
fi

cd jdk
if [ ! -f "build/$CONF/spec.gmk" ]; then
    sh configure \
        --disable-warnings-as-errors \
        --openjdk-target=aarch64-macos-ios \
        --with-conf-name=$CONF \
        --with-boot-jdk="$BOOT_JDK" \
        --with-libffi-include="$LIBFFI/include" \
        --with-libffi-lib="$LIBFFI/lib" \
        --with-cups-include="$CUPS" \
        --with-sysroot="$SYSROOT" \
        --with-extra-cflags="-target $CLANG_TARGET" \
        --with-extra-cxxflags="-target $CLANG_TARGET" \
        --with-extra-ldflags="-target $CLANG_TARGET"
fi
# No images: they link a dynamic libjvm, which iOS can't load. The VM boots from the exploded modules.
targets="static-libs-image java.base-copy java.base-gendata"
for m in $MODULES; do targets="$targets $m-java"; done
make CONF=$CONF $targets
# A module's own files (conf/, properties), where it has any
for m in $MODULES; do
    [ "$m" = java.base ] && continue
    make CONF=$CONF $m-copy > /dev/null 2>&1 || echo "$m: nothing to copy"
done

BUILD=$PWD/build/$CONF
rm -rf "$OUT"/{static,include,lib}
mkdir -p "$OUT/static" "$OUT/include" "$OUT/lib/modules"
cp "$BUILD/images/static-libs/lib/zero/libjvm.a" "$OUT/static/"
for lib in java nio net zip jimage verify extnet fallbackLinker syslookup; do
    cp "$BUILD/images/static-libs/lib/lib$lib.a" "$OUT/static/"
done
cp "$LIBFFI/lib/libffi.a" "$OUT/static/"
strip -S "$OUT"/static/*.a 2> /dev/null || true
cp "$BUILD/jdk/include/jni.h" "$BUILD/jdk/include/ios/jni_md.h" "$OUT/include/"
cp -RL "$BUILD/jdk/conf" "$BUILD/jdk/lib" "$OUT/lib/"
rm -rf "$OUT/lib/lib/"*.dylib "$OUT/lib/lib/"*.dSYM 2> /dev/null || true
for m in $MODULES; do cp -RL "$BUILD/jdk/modules/$m" "$OUT/lib/modules/"; done
find "$OUT/lib/modules" -name '_the.*' -delete
for f in lib/lib/tzdb.dat lib/modules/java.base/java/lang/Object.class lib/modules/jdk.unsupported/sun/misc/Unsafe.class \
    lib/modules/jdk.zipfs/jdk/nio/zipfs/ZipFileSystem.class; do
    [ -f "$OUT/$f" ] || { echo "Missing $f" >&2; exit 1; }
done
du -sh "$OUT"/static/* "$OUT/lib"
