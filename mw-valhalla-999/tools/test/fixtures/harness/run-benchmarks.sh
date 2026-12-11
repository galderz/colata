#!/usr/bin/env bash
# Stub of spring-quarkus-perf-comparison's scripts/perf-lab/run-benchmarks.sh for tools/test (supports epsilon).
# Records its arguments, writes harness-like output into ./run, and fakes Epsilon heap dumps.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
printf '%s\n' "$@" > "$STUB_ARGS_FILE"
[[ -n "${STUB_SLEEP:-}" ]] && sleep "$STUB_SLEEP"
dump_dir="" profiler=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --epsilon-dump-dir) dump_dir="$2"; shift 2 ;;
        --profiler) profiler="$2"; shift 2 ;;
        *) shift ;;
    esac
done
mkdir -p run/target-host/hyperfoil/quarkus3-jvm-0/run/0001
sed -e "s/@START@/$STUB_START/g; s/@RSS0@/$STUB_RSS0/g; s/@RSS1@/$STUB_RSS1/g; s/@TPS@/$STUB_TPS/g; s/@RSSL@/$STUB_RSSL/g; s/@DENS@/$STUB_DENS/g" \
    "$here/metrics-template.json" > run/target-host/metrics.json
sed -e "s/@WARMUP@/$STUB_WARMUP/g; s/@LOAD@/$STUB_LOAD/g" "$here/all-template.json" \
    > run/target-host/hyperfoil/quarkus3-jvm-0/run/0001/all.json
if [[ "$profiler" == epsilon ]]; then
    cp "$STUB_HPROF_START" "$dump_dir/epsilon.quarkus3-jvm-0.start.hprof"
    cp "$STUB_HPROF_END" "$dump_dir/epsilon.quarkus3-jvm-0.end.hprof"
fi
echo "stub harness: done"
