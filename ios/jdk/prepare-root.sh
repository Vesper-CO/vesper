#!/bin/bash
# After `make horizon`: the preparer's folder Vesper carries for "Build on this iPhone" (build/horizon/prepare-root):
# research-lock.json, the exporters' Java sources (their key, which the preparer checks) and their classes. The classes
# are compiled here by a desktop build of the same preparer against the pinned jars, which this downloads from Mojang
# for that and deletes after; only Horizon's own classes go into the app.
#
#   JAVA_HOME=<a JDK 25 or newer> ios/jdk/prepare-root.sh
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
IOS="$(cd "$HERE/.." && pwd)"
SRC="${HORIZON_DIR:-$IOS/build/horizon-src}"
OUT="$IOS/build/horizon/prepare-root"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP" "$SRC/.local"' EXIT

(cd "$SRC" && cargo build -q --profile fast -p horizon-prepare)
PREP="$SRC/target/fast/horizon-prepare"
MCV=$("$PREP" --launch-api --root "$SRC" | python3 -c 'import json, sys; print(json.load(sys.stdin)["minecraft"])')
echo "Compiling the exporters for Minecraft $MCV"
PIN=$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["minecraft"]["manifest_sha1"])' "$SRC/research-lock.json")
# The libraries this machine's preparer asks for
MOJANG_OS=$([ "$(uname)" = Darwin ] && echo osx || echo linux) python3 "$HERE/bench/mojang.py" "$MCV" "$TMP/mc" "$TMP/server.jar" "$PIN"
rm -rf "$SRC/.local"
"$PREP" --prepare --root "$SRC" --server-jar "$TMP/server.jar" --minecraft-dir "$TMP/mc" --output "$TMP/prepared" \
    --java-home "$JAVA_HOME" > "$TMP/prepare.log" 2>&1 || { tail -30 "$TMP/prepare.log"; exit 1; }
bundle="$(dirname "$(find "$SRC/.local/exporters" -mindepth 2 -maxdepth 2 -name manifest.json | head -1)")"
[ -d "$bundle/server" ] || { echo "No exporter bundle in $SRC/.local/exporters" >&2; exit 1; }

rm -rf "$OUT"
mkdir -p "$OUT/exporters" "$OUT/mods/horizon/src/test" "$OUT/crates/horizon-prepare"
cp "$SRC/research-lock.json" "$OUT/"
cp -R "$bundle/server" "$bundle/client" "$bundle/manifest.json" "$OUT/exporters/"
cp -R "$SRC/mods/horizon/src/test/java" "$OUT/mods/horizon/src/test/"
for f in Cargo.toml build.rs output-versions.txt src; do
    [ -e "$SRC/crates/horizon-prepare/$f" ] && cp -R "$SRC/crates/horizon-prepare/$f" "$OUT/crates/horizon-prepare/"
done
# Horizon's classes only, as Horizon's own release checks
stray=$(cd "$OUT" && find exporters -type f ! -path exporters/manifest.json \
    ! \( -name '*.class' \( -path 'exporters/server/dev/horizonlab/parity/*' -o -path 'exporters/client/dev/horizonlab/parity/*' \) \))
[ -z "$stray" ] || { echo "Not Horizon's own: $stray" >&2; exit 1; }
echo "Preparer's folder: $(du -sh "$OUT" | cut -f1), $(find "$OUT/exporters" -name '*.class' | wc -l | tr -d ' ') exporter classes"
