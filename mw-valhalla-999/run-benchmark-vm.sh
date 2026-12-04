#!/usr/bin/env bash
#
# run-benchmark.sh for the Incus VM (tpl-mw-valhalla-vm): same benchmark, CPU affinity for the guest's
# vCPUs, and BPF allocation profiling (--with-prof-bpf), which needs the VM's own kernel.
#
# Options:
#   --src <dir>         source root (default: $HOME/src)
#   --with-preview      run the app with --enable-preview (java.lang.Integer & co. are value classes)
#   --with-vc           build the app with --enable-preview / release 28 (value classes)
#   --with-debug        wait for a debugger on port 5005
#   --with-egc          Epsilon GC + heap dump on OOM
#   --with-prof-ap      async-profiler (JFR output)
#   --with-prof-jfr     built-in JFR with allocation events
#   --with-prof-bpf     bpftrace: exact allocation counts per HotSpot entry point, C2 sites of boxed classes
#                       (scripts/perf-lab/helpers/bpf.yml; the app runs with -XX:-UseTLAB, so it is slow)
#   --with-prof-ap-alloc
#                       async-profiler, every allocation with mixed Java + HotSpot stacks over the same
#                       window as bpf: -e alloc --alloc 1 --cstack vmx, -XX:-UseTLAB, --profiler-window load
#                       (scripts/perf-lab/helpers/async-profiler.yml; slow, like bpf)
#   --with-log-compilation
#                       -XX:+LogCompilation to ~/tmp/compilation-<pid>.log (C2 inlining decisions;
#                       read with: java -jar logc.jar -i <log>, logc.jar from jdk/src/utils/LogCompilation)
#
# Typical BPF run:  ./run-benchmark-vm.sh --with-preview --with-vc --with-prof-bpf
# Report:           run/<timestamp>/target-host/bpf-alloc.quarkus3-jvm-0.txt
#
# CPU affinity in the VM
# ----------------------
# Inside the VM, `lscpu -e` shows 24 vCPUs with core/cache ids 0,9,10,...,31. Those ids are NOT host CPU
# numbers. Incus (limits.cpu = a count) boots QEMU with maxcpus = number of host CPUs (32) and a single vCPU
# (core-id 0), then hot-plugs the other 23 vCPUs into the free slots that QEMU lists highest first: core-ids
# 31..9. The guest's APIC/core ids are those slot ids. With CPU *pinning* (limits.cpu = a CPU list), Incus
# instead pins vCPU i to the i-th listed host CPU, gives the guest contiguous core ids, and mirrors the host
# NUMA nodes (here: one per CCX/L3).
# The guest cannot read limits.cpu (/dev/incus only exposes user.* keys). Measured with a cache-line
# ping-pong between vCPU pairs, which vCPUs share a host L3 (~27 ns vs ~165-215 ns otherwise) changes
# within seconds: the vCPU threads float over the host CPUs. There is no host affinity behind the guest's
# CPU numbers.
# So the layout below only keeps the workloads on separate vCPUs; the host may still put two vCPUs on
# the same CCX, or move them during a run. For stable affinity, pin on the host, e.g.
#   incus config set <instance> limits.cpu=8-31      (24 host CPUs = CCXs 2-7, leaves host CPUs 0-7)
# then rerun `lscpu -e` in the guest (the NODE column then shows the host CCXs) and adjust the layout.
# The sizes follow the bare-metal layout of run-benchmark.sh (app 4, db 3, otel 3, load 3, 1+1);
# vCPU 0 is left to the guest kernel, qDup, sshd and podman, and the monitoring vCPU also hosts the
# bpftrace process (the BPF programs themselves run on the app's vCPUs).
# Each can be overridden from the environment, e.g. CPUS_APP=1-4 ./run-benchmark-vm.sh ...

set -ex

SRC=$HOME/src
REPO=$SRC/spring-quarkus-perf-comparison
BRANCH=main
QDUP_USER=$USER
# requires `make images`
JAVA_HOME=$HOME/src/jdk/build/release-linux-x86_64/images/jdk
PROFILER=none
WITH_PREVIEW=false
WITH_VC=false
WITH_PROF=false
WITH_DEBUG=false

CPUS_APP=${CPUS_APP:-1,2,3,4}
CPUS_DB=${CPUS_DB:-5,6,7}
CPUS_OTEL=${CPUS_OTEL:-8,9,10}
CPUS_LOAD_GEN=${CPUS_LOAD_GEN:-11,12,13}
CPUS_FIRST_REQUEST=${CPUS_FIRST_REQUEST:-14}
CPUS_MONITORING=${CPUS_MONITORING:-15}

# ── argument parsing ─────────────────────────────────────────────────────────

while [[ $# -gt 0 ]]; do
    case "$1" in
        --src)              SRC="$2";            shift 2 ;;
        --with-preview)     WITH_PREVIEW=true;   shift ;;
        --with-vc)          WITH_VC=true;        shift ;;
        --with-debug)       WITH_DEBUG=true;     shift ;;
        --with-egc)         WITH_EGC=true;       shift ;;
        --with-prof-ap)     WITH_PROF_AP=true;   shift ;;
        --with-prof-jfr)    WITH_PROF_JFR=true;  shift ;;
        --with-prof-bpf)    WITH_PROF_BPF=true;  shift ;;
        --with-prof-ap-alloc) WITH_PROF_AP_ALLOC=true; shift ;;
        --with-log-compilation) WITH_LOG_COMPILATION=true; shift ;;
        --help)
            sed -n '2,/^$/{ s/^# \{0,1\}//; p }' "$0"
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            exit 1
            ;;
    esac
done

# ── VM checks ────────────────────────────────────────────────────────────────

# every CPU in the layout must exist in the guest
max_cpu=$(( $(nproc --all) - 1 ))
for cpu in $(echo "$CPUS_APP,$CPUS_DB,$CPUS_OTEL,$CPUS_LOAD_GEN,$CPUS_FIRST_REQUEST,$CPUS_MONITORING" | tr ',' ' '); do
    if (( cpu > max_cpu )); then
        echo "CPU $cpu is not available in this VM (0-$max_cpu); override CPUS_* (see --help)" >&2
        exit 1
    fi
done

# Hot-plugged (unpinned) Incus vCPUs: vCPU 0 has APIC id 0, the others start above it with a gap.
apic1=$(awk '/^apicid/ { if (n++ == 1) { print $3; exit } }' /proc/cpuinfo)
if [[ -n "$apic1" && "$apic1" != 1 ]]; then
    echo "WARNING: vCPUs look hot-plugged and unpinned (vCPU 1 has APIC id $apic1): the host may move them;" \
         "taskset only separates vCPUs. See --help for host-side pinning." >&2
fi

cd $REPO/scripts/perf-lab

#  --quarkus-build-config-args "-Dquarkus.platform.group-id=io.quarkus" \

jvm_args+=(-XX:+UseNUMA)
jvm_args+=(-Dserver.tomcat.threads.max=50 -Dserver.tomcat.threads.min-spare=50)
if [[ "$WITH_PREVIEW" == true ]]; then
    jvm_args+=(--enable-preview)
fi

quarkus_build_args=()
if [[ "$WITH_VC" == true ]]; then
    quarkus_build_args+=(-Dmaven.compiler.enablePreview=true)
    quarkus_build_args+=(-Dmaven.compiler.release=28)
fi

if [[ "$WITH_EGC" == true ]]; then
    jvm_args+=(-XX:+UnlockExperimentalVMOptions)
    jvm_args+=(-XX:+UseEpsilonGC)
    jvm_args+=(-XX:+HeapDumpOnOutOfMemoryError)
    jvm_args+=(-XX:HeapDumpPath=$HOME/tmp/quarkus.hprof)
fi

if [[ "$WITH_PROF_AP" == true ]]; then
    jvm_args+=(-Xlog:gc*:file=$HOME/tmp/gc.log:level,time,tags,uptime)
    PROFILER=jfr
fi

if [[ "$WITH_PROF_JFR" == true ]]; then
    jvm_args+=(-Xlog:gc*:file=$HOME/tmp/gc.log:level,time,tags,uptime)
    PROFILER=syncjfr
fi

if [[ "$WITH_PROF_BPF" == true ]]; then
    # -XX:-UseTLAB is added by the perf-lab harness (helpers/requirements.yml, ensure-jvm-opts)
    PROFILER=bpf
fi

profiler_args=()
if [[ "$WITH_PROF_AP_ALLOC" == true ]]; then
    # every allocation reaches the runtime and is reported to JVMTI (sampling interval 1 byte): exact counts
    jvm_args+=(-XX:-UseTLAB)
    PROFILER=jfr
    profiler_args+=(--profiler-events alloc --profiler-args "--alloc 1 --cstack vmx --chunksize 100g" --profiler-window load)
fi

if [[ "$PROFILER" == jfr ]]; then
    # async-profiler 4.6 (the release the harness downloads) crashes JDK 28 on attach; the local build has
    # the JDK 28 fixes (#1826)
    profiler_args+=(--async-profiler-home "${ASYNC_PROFILER_HOME:-$SRC/async-profiler/build}")
fi

if [[ "$WITH_LOG_COMPILATION" == true ]]; then
    mkdir -p $HOME/tmp
    jvm_args+=(-XX:+UnlockDiagnosticVMOptions -XX:+LogCompilation -XX:LogFile=$HOME/tmp/compilation-%p.log)
fi

if [[ "$WITH_DEBUG" == true ]]; then
    jvm_args+=(-agentlib:jdwp=transport=dt_socket,server=y,suspend=y,address=*:5005)
fi

./run-benchmarks.sh \
  --cpus-app $CPUS_APP \
  --cpus-db $CPUS_DB \
  --cpus-first-request $CPUS_FIRST_REQUEST \
  --cpus-load-gen $CPUS_LOAD_GEN \
  --cpus-monitoring $CPUS_MONITORING \
  --cpus-otel $CPUS_OTEL \
  --description "Local Test (VM)" \
  --drop-fs-caches \
  --graalvm-version 25.0.2-graalce \
  --host 127.0.0.1 \
  --iterations 1 \
  --java-home $JAVA_HOME \
  --jvm-args "${jvm_args[*]}" \
  --jvm-memory "-Xmx512m -Xms512m" \
  --repo-branch $BRANCH \
  --repo-url $REPO \
  --scenario tuned \
  --springboot3-version 3.5.13 \
  --springboot4-version 4.0.5 \
  --output-dir run \
  --profiler $PROFILER \
  "${profiler_args[@]}" \
  --quarkus-version 999-SNAPSHOT \
  --quarkus-build-config-args "${quarkus_build_args[*]}" \
  --runtimes quarkus3-jvm \
  --run-identifier local-1 \
  --tests run-load-test \
  --user $QDUP_USER \
  --use-container-host-network \
  --wait-time 30
