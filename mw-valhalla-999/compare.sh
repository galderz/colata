#!/usr/bin/env bash
#
# compare.sh: compare runs of two variants made with run-benchmark.sh.
#
# Usage:
#   ./compare.sh --a <run dir>... --b <run dir>... [--out <dir>] [--top <n>]
#
# Example:
#   ./compare.sh --a ~/e2e-runs/*-baseline-perf-* --b ~/e2e-runs/*-hib-vc-entitykey-perf-*
#
# Writes two reports from the same data and prints the Markdown one:
#   compare.md     tables to copy into results/<investigation>/ or elsewhere
#   compare.html   self-contained interactive page: per-run strip plots of throughput and RSS, allocation deltas
#                  per class, sortable and filterable tables (open it in a browser; no network needed)
# Default output folder: $RUNS_DIR/compare-<yyyymmdd-hhmm>-<A>-vs-<B>/.
#
# What it compares depends on the runs' mode: perf runs give throughput, RSS and time to first request; epsilon
# runs give allocations per request per class; for bpf runs it adds AllocDiff from the harness
# (scripts/perf-lab/scripts/bpf/AllocDiff.java). It warns when the runs differ in more than the variant.

set -euo pipefail
# shellcheck source=tools/common.sh
source "$(dirname "$0")/tools/common.sh"

a=()
b=()
out=""
top=25
side=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --a)    side=a; shift ;;
        --b)    side=b; shift ;;
        --out)  out="$2"; side=""; shift 2 ;;
        --top)  top="$2"; side=""; shift 2 ;;
        --help) sed -n '2,/^$/{ s/^# \{0,1\}//; p }' "$0"; exit 0 ;;
        -*)     die "unknown option: $1 (see --help)" ;;
        *)
            case "$side" in
                a) a+=("$1") ;;
                b) b+=("$1") ;;
                *) die "run directory '$1' must follow --a or --b" ;;
            esac
            shift ;;
    esac
done
[[ ${#a[@]} -gt 0 && ${#b[@]} -gt 0 ]] || die "give run directories for both --a and --b (see --help)"
for d in "${a[@]}" "${b[@]}"; do
    [[ -f "$d/run.json" ]] || die "$d is not a run directory (no run.json)"
done
require_java25

name_a="$(java_tool tools/Jq.java '.variant.name' "${a[0]}/run.json")"
name_b="$(java_tool tools/Jq.java '.variant.name' "${b[0]}/run.json")"
mode="$(java_tool tools/Jq.java '.mode' "${a[0]}/run.json")"
[[ -n "$out" ]] || out="$RUNS_DIR/compare-$(date +%Y%m%d-%H%M)-$name_a-vs-$name_b"
mkdir -p "$out"

extra=()
if [[ "$mode" == bpf ]]; then
    diff_tool="$HARNESS_REPO/scripts/perf-lab/scripts/bpf/AllocDiff.java"
    if [[ -f "$diff_tool" ]]; then
        join_dirs() { local IFS=,; echo "$*"; }
        da=()
        db=()
        for d in "${a[@]}"; do da+=("$d/harness"); done
        for d in "${b[@]}"; do db+=("$d/harness"); done
        "$JAVA_25_HOME/bin/java" -cp "$("$MW_HOME/tools/jjq.sh")" "$diff_tool" "$(join_dirs "${da[@]}")" "$(join_dirs "${db[@]}")" \
            --labels "$name_a,$name_b" > "$out/bpf-alloc-diff.txt"
        extra+=(--bpf-report "$out/bpf-alloc-diff.txt")
    else
        warn "no $diff_tool (harness branch topic.mw-valhalla-reorg): the report has no bpf section"
    fi
fi

java_tool tools/Compare.java --a "${a[@]}" --b "${b[@]}" --out "$out" --top "$top" \
    --template "$MW_HOME/tools/compare.html.template" "${extra[@]}"
