#!/bin/bash
# Builds Horizon as the shared library Vesper for Android loads (Linux or macOS, with the Android NDK).
#   android/horizon/build.sh   -> android/build/horizon/libvesper_horizon.so
# Needs rustup's aarch64-linux-android target, python3 and the NDK (ANDROID_NDK_HOME, or GitHub's
# ANDROID_NDK_LATEST_HOME). HORIZON_DIR picks the checkout (default android/build/horizon-src); it is
# fetched at HORIZON_SHA when missing.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ANDROID="$(cd "$HERE/.." && pwd)"
ROOT="$(cd "$ANDROID/.." && pwd)"
# The commit Vesper for iOS pins (ios/horizon/build.sh): both phone apps play the same game and take
# the same resources prepared on a PC.
PINNED="$(sed -n 's/^HORIZON_SHA="\${HORIZON_SHA:-\([0-9a-f]\{40\}\)}"$/\1/p' "$ROOT/ios/horizon/build.sh")"
HORIZON_SHA="${HORIZON_SHA:-$PINNED}"
[ -n "$HORIZON_SHA" ] || { echo "No Horizon commit: set HORIZON_SHA"; exit 1; }
SRC="${HORIZON_DIR:-$ANDROID/build/horizon-src}"
OUT="$ANDROID/build/horizon"
PROFILE="${HORIZON_PROFILE:-fast}"
TARGET=aarch64-linux-android
API="${ANDROID_API:-26}"

NDK="${ANDROID_NDK_HOME:-${ANDROID_NDK_LATEST_HOME:-${ANDROID_NDK_ROOT:-}}}"
[ -d "$NDK" ] || { echo "Set ANDROID_NDK_HOME to the Android NDK"; exit 1; }
case "$(uname -s)" in
  Linux) HOST=linux-x86_64 ;;
  Darwin) HOST=darwin-x86_64 ;;
  *) echo "Build on Linux or macOS"; exit 1 ;;
esac
TC="$NDK/toolchains/llvm/prebuilt/$HOST/bin"
export CC_aarch64_linux_android="$TC/aarch64-linux-android$API-clang"
export CXX_aarch64_linux_android="$TC/aarch64-linux-android$API-clang++"
export AR_aarch64_linux_android="$TC/llvm-ar"
export RANLIB_aarch64_linux_android="$TC/llvm-ranlib"
export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$CC_aarch64_linux_android"
# 16 KB pages (Android 15 devices may use them); every exit goes through Vesper (lib.rs, __wrap_exit);
# Horizon's own -Zthreads stays.
export CARGO_TARGET_AARCH64_LINUX_ANDROID_RUSTFLAGS="-Zthreads=8 -C link-arg=-Wl,-z,max-page-size=16384 -C link-arg=-Wl,--wrap=exit"
export CARGO_INCREMENTAL=0
echo "NDK: $NDK ($(sed -n 's/^Pkg.Revision *= *//p' "$NDK/source.properties" 2>/dev/null)), API $API"

if [ ! -d "$SRC/.git" ]; then
  mkdir -p "$SRC"
  git -C "$SRC" init -q
  git -C "$SRC" remote add origin https://github.com/horizon-rust/horizon.git
fi
if [ "$(git -C "$SRC" rev-parse HEAD 2>/dev/null || true)" != "$HORIZON_SHA" ]; then
  git -C "$SRC" fetch -q --depth=1 origin "$HORIZON_SHA"
fi
git -C "$SRC" checkout -q --force "$HORIZON_SHA"
git -C "$SRC" clean -q -fdx -e target

cd "$SRC"
cargo fetch --target "$TARGET" >/dev/null
WINIT="$(ls -d "${CARGO_HOME:-$HOME/.cargo}"/registry/src/*/winit-0.30.13 | head -1)"
# Vesper's name instead of Horizon's, as on desktop and iOS (ios/horizon/rebrand), then Android's changes.
python3 "$ROOT/ios/horizon/rebrand/rebrand.py" "$SRC"
python3 "$HERE/prepare.py" "$WINIT"

mkdir -p "$OUT"
cargo build -p vesper-horizon-android --lib --profile "$PROFILE" --target "$TARGET" 2>&1 | tee "$OUT/cargo.log"
cp "target/$TARGET/$PROFILE/libvesper_horizon.so" "$OUT/"
# The app ships it without symbols (it is large with them); the copy with them stays for crash reports.
"$TC/llvm-strip" --strip-unneeded -o "$OUT/libvesper_horizon.stripped.so" "$OUT/libvesper_horizon.so"
echo "Horizon library: $(du -h "$OUT/libvesper_horizon.so" | cut -f1), stripped $(du -h "$OUT/libvesper_horizon.stripped.so" | cut -f1)"
