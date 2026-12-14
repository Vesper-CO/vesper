#!/bin/bash
# Times horizon-prepare from scratch with one Java mode, as the phone would run it: `jit` (HotSpot as usual), `int`
# (HotSpot's interpreter only, -Xint) or `zero` (the Zero VM iOS gets). Reports the time, each step's time and the
# peak memory of all its JVMs together.
#
#   prepare-timing.sh <mode> <horizon build dir> <JDK home> <minecraft dir> <server jar> [jobs]
set -euo pipefail
MODE=$1 BUILD=$2 JDK=$3 MC=$4 JAR=$5 JOBS=${6:-}
WRAP=$(mktemp -d)
mkdir -p "$WRAP/bin"
for f in "$JDK"/*; do [ "$(basename "$f")" = bin ] || ln -s "$f" "$WRAP/"; done
case $MODE in
    jit) VM=() ;;
    int) VM=(-Xint) ;;
    zero) VM=(-zero -Xshare:off) ;;  # Debian's Zero warns about its CDS archive on stdout, where the workers reply
esac
# horizon-prepare passes -XX:TieredStopAtLevel=1: there is no compiler to stop in -Xint or Zero.
cat > "$WRAP/bin/java" << EOF
#!/bin/bash
args=()
for a in "\$@"; do case "\$a" in -XX:TieredStopAtLevel=*) ;; *) args+=("\$a") ;; esac; done
exec "$JDK/bin/java" ${VM[*]:-} "\${args[@]}"
EOF
chmod +x "$WRAP/bin/java"
"$WRAP/bin/java" -version 2>&1 | sed 's/^/  /'

rm -rf "$BUILD/.local" "$RUNNER_TEMP/prepared-$MODE"
LOG=$RUNNER_TEMP/prepare-$MODE.jsonl
# Peak memory: the sum of every JVM's resident size, sampled each second
(
    peak=0
    while sleep 1; do
        now=$(ps -eo rss=,comm= 2> /dev/null | awk '$2 == "java" {s+=$1} END {print s+0}')
        [ "$now" -gt "$peak" ] && peak=$now && echo "$peak" > "$RUNNER_TEMP/peak-$MODE"
    done
) &
SAMPLER=$!
start=$(date +%s)
set +e
# horizon-prepare looks at JAVA_HOME and PATH before --java-home
( cd "$BUILD" && export JAVA_HOME="$WRAP" PATH="$WRAP/bin:$PATH" && ${JOBS:+env HORIZON_PREPARE_JOBS=$JOBS} ./horizon-prepare --prepare --server-jar "$JAR" --minecraft-dir "$MC" \
    --output "$RUNNER_TEMP/prepared-$MODE" --complete --progress json --java-home "$WRAP" ) > "$LOG" 2> "$RUNNER_TEMP/prepare-$MODE.err"
status=$?
set -e
took=$(( $(date +%s) - start ))
kill $SAMPLER 2> /dev/null || true
jq -r 'select(.message) | .message' "$LOG" | grep -iE 'took|ran |exported|finished|error' | sed 's/^/  /' || true
peak=$(cat "$RUNNER_TEMP/peak-$MODE" 2> /dev/null || echo 0)
line="$MODE${JOBS:+ (jobs $JOBS)}: exit $status, ${took}s, peak JVM memory $((peak / 1024)) MB"
echo "$line"
echo "- $line" >> "$GITHUB_STEP_SUMMARY"
if [ $status -ne 0 ]; then
    tail -20 "$RUNNER_TEMP/prepare-$MODE.err"
    find "$BUILD/.local" -name '*.log' -newer "$LOG" -size +0 2> /dev/null | head -5 | while read -r f; do echo "== $f"; tail -15 "$f"; done
fi
du -sh "$RUNNER_TEMP/prepared-$MODE" 2> /dev/null || true
rm -rf "$RUNNER_TEMP/prepared-$MODE"
