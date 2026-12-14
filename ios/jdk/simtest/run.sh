#!/bin/bash
# The simulator check: builds vesper-simtest for the iOS Simulator (the preparer with its iOS patch, VesperJava.m,
# the Zero VM for the simulator) and runs it in a booted simulator on the real Minecraft files.
#   run.sh <Horizon checkout> <Zero runtime for the simulator> <preparer's folder> <server.jar> <minecraft dir>
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SRC=$1 JDK=$2 ROOT=$3 JAR=$4 MC=$5
OUT="$RUNNER_TEMP/simtest"
rm -rf "$OUT" && mkdir -p "$OUT/crate" "$OUT/bin"
(cd "$SRC" && python3 "$HERE/patch-prepare.py")

cat > "$OUT/crate/Cargo.toml" << TOML
[package]
name = "vesper-prepare-sim"
version = "0.1.0"
edition = "2024"
[lib]
crate-type = ["staticlib"]
path = "$HERE/lib.rs"
[dependencies]
horizon-prepare = { path = "$SRC/crates/horizon-prepare" }
[workspace]
[profile.release]
debug = false
TOML
rustup target add aarch64-apple-ios-sim > /dev/null
export IPHONEOS_DEPLOYMENT_TARGET=17.0
cargo build -q --release --target aarch64-apple-ios-sim --manifest-path "$OUT/crate/Cargo.toml" --target-dir "$OUT/target"

SDK=$(xcrun --sdk iphonesimulator --show-sdk-path)
libs=()
for lib in jvm java nio net zip jimage verify extnet fallbackLinker syslookup; do libs+=("-Wl,-force_load,$JDK/static/lib$lib.a"); done
xcrun --sdk iphonesimulator clang -target arm64-apple-ios17.0-simulator -isysroot "$SDK" -fobjc-arc -O2 \
    -I "$JDK/include" -I "$HERE/../../Natives/vesper" \
    "$HERE/main.m" "$HERE/../../Natives/vesper/VesperJava.m" \
    "$OUT/target/aarch64-apple-ios-sim/release/libvesper_prepare_sim.a" \
    "${libs[@]}" "$JDK/static/libffi.a" -Wl,-export_dynamic -lz -lc++ \
    -framework Foundation -framework CoreFoundation -framework Security -framework SystemConfiguration \
    -o "$OUT/bin/vesper-simtest"
# As in the app: Java's files away from the executable (the app unpacks them into Library/Java/files), named by
# VESPER_JAVA_FILES; java.home is their lib/ (JAVA_HOME, ios/jdk/java-home.patch), Vesper's Java part in lib/vesper-host
rm -rf "$OUT/bin/lib" "$OUT/java-files"
mkdir -p "$OUT/java-files"
cp -R "$JDK/lib" "$OUT/java-files/lib"
mkdir -p "$OUT/java-files/lib/vesper-host"
javac --release 25 -d "$OUT/java-files/lib/vesper-host" "$HERE/../host/xyz/playvesper/java/Host.java"

DEVICE=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
devs = [d for rt, ds in json.load(sys.stdin)["devices"].items() if "iOS" in rt for d in ds if d["name"].startswith("iPhone")]
print(devs[-1]["udid"])')
xcrun simctl boot "$DEVICE" 2> /dev/null || true
xcrun simctl bootstatus "$DEVICE" -b > /dev/null
echo "Simulator: $(xcrun simctl list devices | grep "$DEVICE" | sed 's/^ *//')"
# Each variant in a fresh process (one JVM a process) on a fresh copy of the preparer's folder:
#   name:VAR=value,VAR=value   (SIM_VARIANTS, space-separated; default: the app as it ships)
status=0
for variant in ${SIM_VARIANTS:-app:}; do
    name=${variant%%:*}
    envs=("SIMCTL_CHILD_VESPER_JAVA_FILES=$OUT/java-files")
    IFS=',' read -ra pairs <<< "${variant#*:}"
    for pair in ${pairs[@]+"${pairs[@]}"}; do if [ -n "$pair" ]; then envs+=("SIMCTL_CHILD_$pair"); fi; done
    rm -rf "$OUT/root" "$OUT/prepared-$name"
    cp -R "$ROOT" "$OUT/root"
    echo "== $name ${envs[*]+${envs[*]}}"
    set +e
    env ${envs[@]+"${envs[@]}"} xcrun simctl spawn "$DEVICE" "$OUT/bin/vesper-simtest" "$OUT/root" "$JAR" "$MC" "$OUT/prepared-$name" | tee "$OUT/run-$name.log"
    code=${PIPESTATUS[0]}
    set -e
    echo "- Simulator, $name: $(tail -1 "$OUT/run-$name.log")" >> "$GITHUB_STEP_SUMMARY"
    grep -E "Ran the data|Exported" "$OUT/run-$name.log" | sed 's/^/    /' >> "$GITHUB_STEP_SUMMARY" || true
    if [ "$code" -ne 0 ]; then
        status=$code
        data=$(xcrun simctl getenv "$DEVICE" HOME 2> /dev/null || true)
        for f in "$data/Library/Java/jvm.log" "$OUT/root/.local/"*.log "$OUT/root/.local/datagen/datagen.log" "$OUT/root/.local/"*/*.log; do
            [ -f "$f" ] && { echo "== $f"; tail -40 "$f"; }
        done
    fi
    du -sh "$OUT/prepared-$name" 2> /dev/null || true
done
# Sharing must not change what's made: each variant's resources against the unshared ones
if [ -d "$OUT/prepared-unshared" ]; then
    for dir in "$OUT"/prepared-*; do
        if [ "$dir" = "$OUT/prepared-unshared" ]; then continue; fi
        differ=$(diff -rq "$OUT/prepared-unshared" "$dir" 2> /dev/null | sed "s#$OUT/##g" || true)
        echo "== ${dir##*/} against unshared: $(printf '%s' "$differ" | grep -c . || true) differences"
        printf '%s\n' "$differ" | head -40
        files=$(printf '%s\n' "$differ" | sed -n 's#^Files prepared-unshared/\(.*\) and .* differ$#\1#p')
        if [ -n "$files" ]; then python3 "$HERE/compare.py" "$OUT/prepared-unshared" "$dir" $files | tee -a "$GITHUB_STEP_SUMMARY"; fi
        echo "- ${dir##*/} against unshared: $(printf '%s' "$differ" | grep -c . || true) files differ" >> "$GITHUB_STEP_SUMMARY"
    done
fi
exit "$status"
