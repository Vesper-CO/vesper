#!/bin/bash
# Builds Horizon as a static library for the Vesper iOS app (macOS, Apple Silicon or Intel).
#   ios/horizon/build.sh            -> ios/build/horizon/libvesper_horizon.a and link-flags.txt
# Needs rustup's aarch64-apple-ios target and python3. HORIZON_DIR picks the checkout
# (default ios/build/horizon-src); it is fetched at HORIZON_SHA when missing.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
IOS="$(cd "$HERE/.." && pwd)"
# The same commit as the nightly desktop Vesper plays, so resources prepared on a PC fit. The Monday
# workflow (ios-horizon-update.yml) moves it to each newer Horizon release that builds.
HORIZON_SHA="${HORIZON_SHA:-0342a42bd8279d6d5ba4b06ef6f3271b797f5667}"
SRC="${HORIZON_DIR:-$IOS/build/horizon-src}"
OUT="$IOS/build/horizon"
PROFILE="${HORIZON_PROFILE:-fast}"
TARGET=aarch64-apple-ios

# mimalloc calls ___chkstk_darwin, which iOS has from 13; Vesper needs 14.
export IPHONEOS_DEPLOYMENT_TARGET=14.0
export CARGO_INCREMENTAL=0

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
# The app tells old game files and mods apart by this version, so it has to be Horizon's.
GAME="$(sed -n 's/^pub const VANILLA_VERSION: &str = "\(.*\)";$/\1/p' crates/horizon-core/src/version.rs)"
grep -qF "VESPER_HORIZON_GAME @\"$GAME\"" "$IOS/Natives/vesper/VesperHorizon.h" || {
  echo "This Horizon plays Minecraft $GAME: set VESPER_HORIZON_GAME in ios/Natives/vesper/VesperHorizon.h"; exit 1; }
cargo fetch --target "$TARGET" >/dev/null
WINIT="$(ls -d "${CARGO_HOME:-$HOME/.cargo}"/registry/src/*/winit-0.30.13 | head -1)"
# Vesper's name instead of Horizon's, as on desktop (rebrand/README.md), then the iOS changes.
python3 "$HERE/rebrand/rebrand.py" "$SRC"
python3 "$HERE/prepare.py" "$WINIT"

mkdir -p "$OUT"
# Native mods from Horizon's library that the iPhone can build, compiled into the game; their packages go into the
# app beside the executable (Makefile). VESPER_NATIVE_MODS=none builds without them.
python3 "$HERE/native_mods.py" "$SRC" "$OUT/native-mods"
# --print native-static-libs names what the Xcode link needs beside the library.
cargo rustc -p vesper-horizon --lib --crate-type staticlib --profile "$PROFILE" --target "$TARGET" \
  -- --print native-static-libs 2>&1 | tee "$OUT/cargo.log"
cp "target/$TARGET/$PROFILE/libvesper_horizon.a" "$OUT/"
# The wasm standard library member every wasm mod links against: the game looks for it beside its
# executable and refuses wasm mods without it. Built for wasm32 by Horizon's own mod tool (it installs its
# pinned Rust); the same file on every host (Horizon's wasm-std-hosts check). VESPER_WASM_STD=none skips it.
if [ "${VESPER_WASM_STD:-}" != none ]; then
  cargo run --locked --release -p cargo-horizon-mod -- wasm-std "$OUT/horizon-wasm-std.wasm"
  echo "Wasm std member: $(du -h "$OUT/horizon-wasm-std.wasm" | cut -f1)"
fi
sed -n 's/.*native-static-libs: //p' "$OUT/cargo.log" | tail -1 > "$OUT/link-flags.txt"
echo "Horizon library: $(du -h "$OUT/libvesper_horizon.a" | cut -f1); link flags: $(cat "$OUT/link-flags.txt")"
