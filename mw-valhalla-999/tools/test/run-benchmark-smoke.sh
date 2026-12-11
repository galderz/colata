#!/usr/bin/env bash
#
# run-benchmark-smoke.sh: run-benchmark.sh and compare.sh end to end against a stub harness
# (fixtures/harness/run-benchmarks.sh), in a temporary folder. Covers perf runs, the run directory and run.json,
# the time limit and cleanup path, --dry-run, compare.sh on the result, and (when jol-cli is available) the
# Epsilon path: heap dumps -> JOL heapdump-stats -> allocations per request.
# Run by tools/test.sh; exits non-zero on the first failed expectation.

set -euo pipefail
# shellcheck source=../common.sh
source "$(dirname "$0")/../common.sh"
cd "$MW_HOME" || exit 1

T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
fail() { echo "smoke: FAIL: $*" >&2; [[ -f "$T/out.log" ]] && tail -30 "$T/out.log" >&2; exit 1; }
args_have() { grep -qxF -- "$1" "$STUB_ARGS_FILE" || fail "harness arguments lack '$1'"; }
args_lack() { ! grep -qF -- "$1" "$STUB_ARGS_FILE" || fail "harness arguments contain '$1'"; }
jq_eq() { local got; got="$(java_tool tools/Jq.java "$1" "$2")"; [[ "$got" == "$3" ]] || fail "$2: $1 is '$got', expected '$3'"; }

# a fake harness checkout, variant, build record and Maven repository
H="$T/harness"
mkdir -p "$H/scripts/perf-lab" "$T/variants" "$T/target/builds" "$T/m2/io/quarkus/quarkus-bom/999-SNAPSHOT"
cp tools/test/fixtures/harness/* "$H/scripts/perf-lab/"
git -C "$H" init -q
git -C "$H" add -A
git -C "$H" -c user.name=smoke -c user.email=smoke@localhost commit -qm stub
cp config/variants/baseline.env "$T/variants/smoke.env"
echo '{"hibernate": {"version": "8.0.0.CR1-smoke", "ref": "8.0.0.CR1", "sha": "0000"}, "quarkus": {"sha": "1111"}}' \
    > "$T/target/builds/smoke.json"
echo '<hibernate-orm.version>8.0.0.CR1-smoke</hibernate-orm.version>' \
    > "$T/m2/io/quarkus/quarkus-bom/999-SNAPSHOT/quarkus-bom-999-SNAPSHOT.pom"

export HARNESS_REPO="$H" VARIANTS_DIR="$T/variants" TARGET_DIR="$T/target" M2_REPO="$T/m2" RUNS_DIR="$T/runs"
export JAVA_28_HOME="$JAVA_25_HOME" MW_NO_HOOK=1
export STUB_ARGS_FILE="$T/args.txt" STUB_START=300 STUB_RSS0=100 STUB_RSS1=140 STUB_TPS=15000 STUB_RSSL=380
export STUB_DENS=39.5 STUB_WARMUP=1800000 STUB_LOAD=450000

# 1. two perf runs
./run-benchmark.sh --variant smoke --mode perf --env metal --runs 2 >"$T/out.log" 2>&1 || fail "perf runs"
mapfile -t perf < <(ls -d "$RUNS_DIR"/*-smoke-perf-*)
[[ ${#perf[@]} -eq 2 ]] || fail "expected 2 perf run directories, got ${#perf[@]}"
for d in "${perf[@]}"; do
    jq_eq '.status' "$d/run.json" ok
    jq_eq '.mode' "$d/run.json" perf
    jq_eq '.build.hibernate.version' "$d/run.json" 8.0.0.CR1-smoke
    [[ -f "$d/harness/target-host/metrics.json" ]] || fail "$d: no harness output"
done
args_have --java-home
args_have "$JAVA_25_HOME"
args_have none
args_have "-Dmaven.compiler.enablePreview=true -Dmaven.compiler.release=28"
args_lack --tests
grep -qF -- "--enable-preview" "$STUB_ARGS_FILE" || fail "no --enable-preview in the JVM arguments"
[[ $(grep -c . "$RUNS_DIR/durations.tsv") -eq 2 ]] || fail "durations.tsv should have 2 lines"

# 2. a run over its time limit is stopped, cleaned up and recorded as timeout
STUB_SLEEP=30 ./run-benchmark.sh --variant smoke --mode perf --env metal --timeout-min 0.05 >"$T/out.log" 2>&1 \
    || fail "timeout run should still exit 0"
d=""
for x in "$RUNS_DIR"/*-smoke-perf-*; do
    [[ " ${perf[*]} " == *" $x "* ]] || d="$x"
done
[[ -n "$d" ]] || fail "no run directory for the timeout run"
jq_eq '.status' "$d/run.json" timeout
jq_eq '.exit_code' "$d/run.json" 124
grep -q "cleanup:" "$T/out.log" || fail "cleanup did not run after the timeout"

# 3. --dry-run prints the command and creates nothing
before="$(ls "$RUNS_DIR" | wc -l)"
./run-benchmark.sh --variant smoke --mode perf --env metal --dry-run >"$T/out.log" 2>&1 || fail "dry run"
grep -q -- "--run-identifier" "$T/out.log" || fail "dry run did not print the harness command"
./run-benchmark.sh --variant smoke --mode epsilon --env metal --dry-run >"$T/out.log" 2>&1 || fail "epsilon dry run"
grep -q "window steady" "$T/out.log" || fail "Epsilon's default window is not steady"
[[ "$(ls "$RUNS_DIR" | wc -l)" == "$before" ]] || fail "dry run created files"

# 4. compare.sh on the perf runs
./compare.sh --a "${perf[0]}" --b "${perf[1]}" --out "$T/cmp" >"$T/out.log" 2>&1 || fail "compare.sh"
[[ -s "$T/cmp/compare.md" && -s "$T/cmp/compare.html" ]] || fail "compare.sh wrote no reports"
grep -q "| Throughput (req/s) | 15,000.0 | 15,000.0 |" "$T/cmp/compare.md" || fail "compare.md lacks the throughput row"

# 5. Epsilon: heap dumps -> heapdump-stats -> allocations per request (needs jol-cli)
if [[ -n "${JOL_JAR:-}" || -f "$HOME/.m2/repository/org/openjdk/jol/jol-cli/$JOL_VERSION/jol-cli-$JOL_VERSION-full.jar" ]] \
    || command -v mvn >/dev/null 2>&1; then
    "$JAVA_25_HOME/bin/java" -XX:+UnlockExperimentalVMOptions -XX:+UseEpsilonGC -Xmx512m \
        tools/test/HeapDumps.java "$T/start.hprof" "$T/end.hprof" 300000 >/dev/null 2>&1 || fail "HeapDumps.java"
    export STUB_HPROF_START="$T/start.hprof" STUB_HPROF_END="$T/end.hprof" STUB_LOAD=100000
    ./run-benchmark.sh --variant smoke --mode epsilon --window steady --env metal >"$T/out.log" 2>&1 || fail "epsilon run"
    e="$(ls -d "$RUNS_DIR"/*-smoke-epsilon-*)"
    jq_eq '.status' "$e/run.json" ok
    args_have epsilon
    args_have --epsilon-dump-dir
    args_have "$e"
    args_have steady
    args_have "-Xmx32g"
    grep -qF -- "-XX:+UseEpsilonGC" "$STUB_ARGS_FILE" || fail "no Epsilon GC in the JVM arguments"
    ls "$e"/heapdump-stats.*.start.txt "$e"/heapdump-stats.*.end.txt >/dev/null 2>&1 || fail "no heapdump-stats files"
    ! ls "$e"/*.hprof >/dev/null 2>&1 || fail "heap dumps were not deleted"
    ./compare.sh --a "$e" --b "$e" --out "$T/cmp-eps" >"$T/out.log" 2>&1 || fail "compare.sh on epsilon runs"
    # 300,000 Integers between the dumps, 100,000 load-phase requests: 3 per request (a few more from the JVM)
    line="$(grep -F '`java.lang.Integer` (watched)' "$T/cmp-eps/compare.md")"
    [[ "$line" == *"| 3.0"* ]] || fail "expected about 3.0 Integer allocations per request, got: $line"
    echo "smoke: epsilon path checked"
else
    echo "smoke: epsilon path skipped (no jol-cli and no mvn)"
fi
echo "smoke: ok"
