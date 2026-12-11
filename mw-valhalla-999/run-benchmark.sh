#!/usr/bin/env bash
#
# run-benchmark.sh: one or more runs of the spring-quarkus-perf-comparison benchmark for one variant.
#
# Every mode runs the benchmark through the harness (scripts/perf-lab/run-benchmarks.sh in $HARNESS_REPO) on the
# snapshot JDK, against the libraries build.sh installed for the variant. Replaces run-benchmark.sh and
# run-benchmark-vm.sh (archived in archive-2026-12-pre-reorg/).
#
# Usage:
#   ./run-benchmark.sh --variant <name> --mode <mode> [options]
#
# Modes:
#   perf       throughput and RSS: the harness's own tests (time to first request, RSS, load test), no profiler
#   epsilon    Epsilon GC, heap dumps at the load boundaries, JOL heapdump-stats per dump (needs the harness
#              branch with --profiler epsilon); the .hprof files are deleted afterwards unless --keep-hprof
#   bpf        exact allocation counts per HotSpot entry point and site (bpftrace; VM only; slow)
#   ap-alloc   async-profiler, every allocation with Java + HotSpot stacks (slow)
#
# Options:
#   --variant <name>     config/variants/<name>.env; build it first with ./build.sh --variant <name>
#   --mode <mode>        perf | epsilon | bpf | ap-alloc
#   --runs <n>           consecutive runs (default 1)
#   --env <name>         metal | vm | auto (default auto: config/envs/<name>.env)
#   --window <w>         steady: the 30 s load phase only (default for epsilon; epsilon only for now)
#                        load: from before the warm-up to the end of the load (default for the other modes)
#   --log-compilation    -XX:+LogCompilation into the run directory
#   --debug              wait for a debugger on port 5005
#   --keep-hprof         keep Epsilon heap dumps
#   --timeout-min <n>    run time limit in minutes, decimals allowed (default: 1.5 x the median of the last
#                        5 successful runs of this env and mode, else the env's RUN_TIMEOUT_MIN)
#   --dry-run            print the harness command and the run directory, run nothing
#   --help               this text
#
# Each run writes ~/e2e-runs/<yyyymmdd-hhmm>-<variant>-<mode>-<n>/ (RUNS_DIR): run.json (what ran and how it
# ended), harness/ (the harness output), compilation logs, heap stats. Compare runs with ./compare.sh.
# A run that exceeds its limit is stopped, tools/cleanup.sh removes what it left behind, run.json says timeout.

set -euo pipefail
# shellcheck source=tools/common.sh
source "$(dirname "$0")/tools/common.sh"

VARIANT_NAME=""
MODE=""
RUNS=1
ENV_CHOICE=auto
WINDOW=""
LOG_COMPILATION=false
DEBUG=false
KEEP_HPROF=false
TIMEOUT_MIN=""
DRY_RUN=false

while [[ $# -gt 0 ]]; do
    case "$1" in
        --variant)         VARIANT_NAME="$2"; shift 2 ;;
        --mode)            MODE="$2";         shift 2 ;;
        --runs)            RUNS="$2";         shift 2 ;;
        --env)             ENV_CHOICE="$2";   shift 2 ;;
        --window)          WINDOW="$2";       shift 2 ;;
        --log-compilation) LOG_COMPILATION=true; shift ;;
        --debug)           DEBUG=true;        shift ;;
        --keep-hprof)      KEEP_HPROF=true;   shift ;;
        --timeout-min)     TIMEOUT_MIN="$2";  shift 2 ;;
        --dry-run)         DRY_RUN=true;      shift ;;
        --help)            sed -n '2,/^$/{ s/^# \{0,1\}//; p }' "$0"; exit 0 ;;
        *)                 die "unknown option: $1 (see --help)" ;;
    esac
done

[[ -n "$VARIANT_NAME" ]] || die "--variant is required (see --help)"
[[ " perf epsilon bpf ap-alloc " == *" $MODE "* ]] || die "--mode must be perf, epsilon, bpf or ap-alloc"
[[ "$RUNS" =~ ^[1-9][0-9]*$ ]] || die "--runs must be a positive number"
if [[ -z "$WINDOW" ]]; then
    if [[ "$MODE" == epsilon ]]; then WINDOW=steady; else WINDOW=load; fi
fi
[[ "$WINDOW" == load || "$WINDOW" == steady ]] || die "--window must be load or steady"
[[ "$WINDOW" == steady && "$MODE" != epsilon ]] && die "--window steady is only implemented for epsilon"
[[ -z "$TIMEOUT_MIN" || "$TIMEOUT_MIN" =~ ^[0-9]+(\.[0-9]+)?$ ]] || die "--timeout-min must be a number of minutes"

load_variant "$VARIANT_NAME"
load_env "$ENV_CHOICE"
"$MW_HOME/tools/check.sh" --quick

# ── preflight ────────────────────────────────────────────────────────────────

HARNESS_DIR="$HARNESS_REPO/scripts/perf-lab"
BUILD_RECORD="$TARGET_DIR/builds/$VARIANT.json"
if [[ "$DRY_RUN" == false ]]; then
    require_cmd git timeout
    require_java25
    require_java28
    require_repo "$HARNESS_REPO"
    [[ -x "$HARNESS_DIR/run-benchmarks.sh" ]] || die "no harness at $HARNESS_DIR"
    [[ -f "$BUILD_RECORD" ]] || die "no build record $BUILD_RECORD: run ./build.sh --variant $VARIANT first"
    # The Maven repository holds one variant at a time: the Quarkus BOM must point at this variant's Hibernate
    hib_version="$(java_tool tools/Jq.java '.hibernate.version' "$BUILD_RECORD")"
    bom="$M2_REPO/io/quarkus/quarkus-bom/999-SNAPSHOT/quarkus-bom-999-SNAPSHOT.pom"
    grep -q "$hib_version" "$bom" 2>/dev/null \
        || die "$M2_REPO holds another variant's Quarkus build (BOM does not reference $hib_version): run ./build.sh --variant $VARIANT"
    if [[ -n "$(git -C "$HARNESS_REPO" status --porcelain --untracked-files=no)" ]]; then
        warn "$HARNESS_REPO has uncommitted changes; run.json records only its commit"
    fi
fi
if [[ "$MODE" == bpf && "$SUPPORTS_BPF" != true ]]; then
    die "bpf mode needs uprobes on a kernel of its own: use the VM (--env vm)"
fi
if [[ "$MODE" == epsilon && "$DRY_RUN" == false ]] && ! grep -q 'epsilon' "$HARNESS_DIR/run-benchmarks.sh"; then
    die "the harness in $HARNESS_REPO has no --profiler epsilon: check out its topic.mw-valhalla-reorg branch"
fi
if [[ "${VM_CPU_CHECKS:-false}" == true ]]; then
    max_cpu=$(( $(nproc --all) - 1 ))
    for cpu in ${CPUS_APP//,/ } ${CPUS_DB//,/ } ${CPUS_OTEL//,/ } ${CPUS_LOAD_GEN//,/ } $CPUS_FIRST_REQUEST $CPUS_MONITORING; do
        (( cpu <= max_cpu )) || die "CPU $cpu is not available here (0-$max_cpu); override CPUS_* in the environment"
    done
    apic1=$(awk '/^apicid/ { if (n++ == 1) { print $3; exit } }' /proc/cpuinfo)
    if [[ -n "$apic1" && "$apic1" != 1 ]]; then
        warn "vCPUs look hot-plugged and unpinned (vCPU 1 has APIC id $apic1): the host may move them"
    fi
fi

# ── harness arguments ────────────────────────────────────────────────────────

# shellcheck disable=SC2206
jvm_args=($HARNESS_BASE_JVM_ARGS)
[[ "$RUN_PREVIEW" == true ]] && jvm_args+=(--enable-preview)
quarkus_build_args=()
[[ "$APP_PREVIEW" == true ]] && quarkus_build_args+=(-Dmaven.compiler.enablePreview=true -Dmaven.compiler.release=28)
jvm_memory="$HARNESS_JVM_MEMORY"
profiler=none
profiler_args=()
tests=(--tests run-load-test)

case "$MODE" in
    perf)
        tests=()   # the harness default: measure-time-to-first-request, measure-rss, run-load-test
        ;;
    epsilon)
        jvm_args+=(-XX:+UnlockExperimentalVMOptions -XX:+UseEpsilonGC -XX:+ExitOnOutOfMemoryError)
        jvm_memory="-Xmx$EPSILON_HEAP"
        profiler=epsilon
        ;;
    bpf)
        # the harness adds -XX:-UseTLAB (helpers/requirements.yml, ensure-jvm-opts)
        profiler=bpf
        ;;
    ap-alloc)
        # every allocation reaches the runtime and is reported to JVMTI (sampling interval 1 byte): exact counts
        jvm_args+=(-XX:-UseTLAB)
        profiler=jfr
        profiler_args+=(--profiler-events alloc --profiler-args "--alloc 1 --cstack vmx --chunksize 100g" --profiler-window load)
        # async-profiler 4.6 (the release the harness downloads) crashes JDK 28 on attach; use a local build
        profiler_args+=(--async-profiler-home "$ASYNC_PROFILER_HOME")
        ;;
esac
[[ "$DEBUG" == true ]] && jvm_args+=("-agentlib:jdwp=transport=dt_socket,server=y,suspend=y,address=*:5005")

harness_command() {   # harness_command <run dir> <run id>
    local run_dir="$1" run_id="$2" extra=()
    if [[ "$LOG_COMPILATION" == true ]]; then
        extra+=(-XX:+UnlockDiagnosticVMOptions -XX:+LogCompilation "-XX:LogFile=$run_dir/compilation-%p.log")
    fi
    local all_jvm_args=("${jvm_args[@]}" "${extra[@]}")
    local p_args=("${profiler_args[@]}")
    if [[ "$MODE" == epsilon ]]; then
        p_args+=(--epsilon-dump-dir "$run_dir" --profiler-window "$WINDOW")
    fi
    HARNESS_CMD=(./run-benchmarks.sh
        --cpus-app "$CPUS_APP"
        --cpus-db "$CPUS_DB"
        --cpus-first-request "$CPUS_FIRST_REQUEST"
        --cpus-load-gen "$CPUS_LOAD_GEN"
        --cpus-monitoring "$CPUS_MONITORING"
        --cpus-otel "$CPUS_OTEL"
        --description "$ENV_DESCRIPTION"
        --drop-fs-caches
        --graalvm-version "$HARNESS_GRAALVM_VERSION"
        --host 127.0.0.1
        --iterations 1
        --java-home "$JAVA_28_HOME"
        --jvm-args "${all_jvm_args[*]}"
        --jvm-memory "$jvm_memory"
        --repo-branch "$HARNESS_BRANCH"
        --repo-url "$HARNESS_REPO"
        --scenario "$HARNESS_SCENARIO"
        --springboot3-version "$HARNESS_SPRINGBOOT3_VERSION"
        --springboot4-version "$HARNESS_SPRINGBOOT4_VERSION"
        --output-dir run
        --profiler "$profiler"
        "${p_args[@]}"
        --quarkus-version "$HARNESS_QUARKUS_VERSION"
        --quarkus-build-config-args "${quarkus_build_args[*]}"
        --runtimes "$HARNESS_RUNTIME"
        --run-identifier "$run_id"
        "${tests[@]}"
        --user "${USER:-$(id -un)}"
        --use-container-host-network
        --wait-time 30)
}

# ── time limit ───────────────────────────────────────────────────────────────

DURATIONS="$RUNS_DIR/durations.tsv"
time_limit_min() {
    if [[ -n "$TIMEOUT_MIN" ]]; then echo "$TIMEOUT_MIN"; return; fi
    local recent
    recent="$(awk -F'\t' -v e="$ENV_NAME" -v m="$MODE" '$2 == e && $3 == m && $4 == "ok" { print $5 }' "$DURATIONS" 2>/dev/null | tail -5)"
    if (( $(grep -c . <<<"$recent") >= 3 )); then
        # 1.5 x the median of the last five successful runs, rounded up to whole minutes
        sort -n <<<"$recent" | awk '{ a[NR] = $1 } END { m = (NR % 2) ? a[(NR + 1) / 2] : (a[NR / 2] + a[NR / 2 + 1]) / 2; print int(m * 1.5 / 60) + 1 }'
    else
        echo "$RUN_TIMEOUT_MIN"
    fi
}

# ── runs ─────────────────────────────────────────────────────────────────────

stamp="$(date +%Y%m%d-%H%M)"
for n in $(seq 1 "$RUNS"); do
    run_id="$stamp-$VARIANT-$MODE-$n"
    run_dir="$RUNS_DIR/$run_id"
    [[ -e "$run_dir" ]] && run_dir="$run_dir-$(date +%S)" && run_id="$(basename "$run_dir")"
    harness_command "$run_dir" "$run_id"
    limit="$(time_limit_min)"

    echo "============================================================"
    echo " Run $n/$RUNS: $run_id"
    echo " Variant $VARIANT, mode $MODE, window $WINDOW, env $ENV_NAME, limit ${limit} min"
    echo " Output: $run_dir"
    echo "============================================================"
    if [[ "$DRY_RUN" == true ]]; then
        echo "cd $HARNESS_DIR && timeout --signal=INT --kill-after=120 ${limit}m \\"
        printf '  %q \\\n' "${HARNESS_CMD[@]}"
        echo
        continue
    fi

    mkdir -p "$run_dir"
    if [[ -e "$HARNESS_DIR/run" ]]; then
        orphan="$RUNS_DIR/orphan-$(date +%Y%m%d-%H%M%S)-harness-run"
        warn "moving a previous harness output $HARNESS_DIR/run to $orphan"
        mv "$HARNESS_DIR/run" "$orphan"
    fi
    started="$(date -Is)"
    SECONDS=0
    set +e
    (cd "$HARNESS_DIR" && timeout --signal=INT --kill-after=120 "${limit}m" "${HARNESS_CMD[@]}") 2>&1 | tee "$run_dir/run-benchmark.log"
    rc=${PIPESTATUS[0]}
    set -e
    duration=$SECONDS
    case "$rc" in
        0)   status=ok ;;
        124) status=timeout ;;
        *)   status=failed ;;
    esac
    if [[ "$status" != ok ]]; then
        warn "run $run_id ended with status $status (exit $rc); cleaning up"
        "$MW_HOME/tools/cleanup.sh" || warn "tools/cleanup.sh reported problems"
    fi
    [[ -e "$HARNESS_DIR/run" ]] && mv "$HARNESS_DIR/run" "$run_dir/harness"

    if [[ "$MODE" == epsilon ]]; then
        for hprof in "$run_dir"/*.hprof; do
            [[ -e "$hprof" ]] || continue
            name="$(basename "$hprof" .hprof)"
            "$MW_HOME/alloc-profiling/heapdump-stats.sh" "$hprof" "$run_dir/heapdump-stats.$name.txt"
            [[ "$KEEP_HPROF" == true ]] || rm -f "$hprof"
        done
    fi

    args=(
        "run_id=$run_id"
        "status=$status"
        "exit_code:=$rc"
        "started=$started"
        "duration_s:=$duration"
        "time_limit_min:=$limit"
        "mode=$MODE"
        "window=$WINDOW"
        "env=$ENV_NAME"
        "host=$(hostname)"
        "kernel=$(uname -r)"
        "variant.name=$VARIANT"
    )
    for k in "${VARIANT_KEYS[@]}"; do args+=("variant.$k=${!k}"); done
    args+=(
        "build=@$BUILD_RECORD"
        "harness.repo=$HARNESS_REPO"
        "harness.sha=$(git_sha "$HARNESS_REPO" HEAD)"
        "harness.branch=$(git -C "$HARNESS_REPO" rev-parse --abbrev-ref HEAD)"
        "colata.sha=$(git_sha "$MW_HOME" HEAD)"
        "jdk.java28=$(java_version "$JAVA_28_HOME")"
        "options.log_compilation:=$LOG_COMPILATION"
        "options.debug:=$DEBUG"
        "command=$(printf '%q ' "${HARNESS_CMD[@]}")"
    )
    java_tool tools/Manifest.java "$run_dir/run.json" "${args[@]}"
    mkdir -p "$RUNS_DIR"
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$run_id" "$ENV_NAME" "$MODE" "$status" "$duration" "$run_dir" >> "$DURATIONS"

    info "run $run_id: $status after $((duration / 60)) min $((duration % 60)) s -> $run_dir"
done
