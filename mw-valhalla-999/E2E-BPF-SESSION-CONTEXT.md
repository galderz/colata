# Session context: BPF allocation profiling of the end-to-end benchmark

Read this first when continuing this work in a new session. It covers porting the alloc-exp BPF
experiment (`alloc-exp/`, see `alloc-exp/docs/SESSION-CONTEXT.md` for that earlier work) to the
spring-quarkus-perf-comparison benchmark, running in the isx VM.

## 1. The request

Acting as an OpenJDK/GraalVM engineer: profile `~/src/spring-quarkus-perf-comparison` with BPF to
learn about allocations of Java boxed numeric classes (value classes with `--enable-preview`,
JEP 401), porting the standalone `alloc-exp` experiment. Concretely:

1. Copy `run-benchmark.sh` to `run-benchmark-vm.sh` and choose the `--cpus-*` layout for the VM
   (the original uses bare-metal host CPU numbers 0-31; the VM shows 24 vCPUs with odd core ids).
   Find out what CPUs the VM was given and whether they have affinity.
2. Add `--with-prof-bpf` to `run-benchmark-vm.sh`.
3. Add a helper in `scripts/perf-lab/helpers/` (modelled on `async-profiler.yml`).
4. Add `config.profiler.name: bpf` in `scripts/perf-lab/main.yml`.
5. Run with `--with-preview --with-vc --with-prof-bpf`.

All of this is done and validated end to end (section 4).

Second session (section 7): inlining at the `Long` allocation sites, line numbers / stacks for the sites
(SA scopes for bpf), async-profiler `cstack=vmx` over the same window and its comparison with bpf, and
whether `-XX:-UseTLAB --alloc 1` equals the bpf counts. Results: `e2e-bpf-results/LONG-SITES-AND-AP-VS-BPF.md`.
Next steps are in section 6.

## 2. Where things are (all local commits, NOT pushed)

| repo | branch | commits | content |
|---|---|---|---|
| `~/src/spring-quarkus-perf-comparison` | `topic.mw-valhalla` | `03696f3`, `7492928` | bpf profiler: `scripts/perf-lab/helpers/bpf.yml`, `scripts/perf-lab/scripts/bpf/{bpf-alloc.sh,alloc_ctx.bt.in,alloc-report.py,PcScopes.java}`, `main.yml`, `helpers/requirements.yml`, `run-benchmarks.sh`, `README.md`; session 2: async-profiler alloc mode (`helpers/async-profiler.yml`, `scripts/async-profiler/{JfrAllocCollapsed.java,ap-alloc-report.py}`, `--profiler-events/-args/-window`, `--async-profiler-home`) |
| `~/src/colata` | `main` (rebased on origin/main) | `15be92a`, `671d2fa`, `10d493f` + session 2 commit | alloc-exp bpftrace-0.26 fixes, `mw-valhalla-999/run-benchmark-vm.sh`, this file, `mw-valhalla-999/e2e-bpf-results/` (text reports only), session 2: `inline-path.py`, `compare-bpf-ap.py` |

If the new session runs on a different instance, push these first (or copy the repos), otherwise
they are lost with this instance. Raw data of session 2 (JFR, collapsed stacks, bpf raw/scopes, LogCompilation
logs and `logc -i` outputs) is in `~/e2e-runs/{bpf-1,bpf-2,ap-1,ap-2}` (not committed, 7 GB); sources of the
OpenTelemetry / Micrometer jars in `~/e2e-runs/src`; `logc.jar` in `~/tools/`.

Environment of this session: isx VM from template `tpl-mw-valhalla-vm` (Fedora 45, kernel 7.3.5,
bpftrace v0.26.0, no kernel BTF, 24 vCPUs, 58 GB RAM, passwordless sudo). JDK
`~/src/jdk/build/release-linux-x86_64/images/jdk` (`28-internal`, jdk commit 4626910), debuginfo in
`~/src/jdk/build/release-linux-x86_64/support/modules_libs/java.base/server/libjvm.debuginfo`.
Quarkus `999-SNAPSHOT` and `hibernate-core 8.0.0.CR1-custom` are in `~/.m2` (built with
`build-with-preview.sh` / `build-custom-hibernate-quarkus.sh`). If the instance is new, these have to
exist again before the benchmark builds.

## 3. How to run

```bash
cd ~/src/colata/mw-valhalla-999
./run-benchmark-vm.sh --with-preview --with-vc --with-prof-bpf    # ~5 min (+ first-run SDKMAN/GraalVM install)
./run-benchmark-vm.sh --with-preview --with-vc --with-prof-ap-alloc --with-log-compilation  # async-profiler, ~5.5 min
./run-benchmark-vm.sh --help                                      # options + CPU layout explanation
```
- Output: `~/src/spring-quarkus-perf-comparison/scripts/perf-lab/run/target-host/bpf-alloc.quarkus3-jvm-0.{txt,raw,perf.map,scopes,bt,bpftrace.log}`,
  async-profiler: `.../target-host/jfr.quarkus3-jvm-0.jfr{,.alloc.collapsed,.alloc.txt}`; `--with-log-compilation`
  writes `~/tmp/compilation-<pid>.log` (move it away before the next run). Requests per run (for per-request
  numbers): sum of `requestCount` over the phases in `target-host/hyperfoil/*/run/*/all.json`.
  (`--output-dir run`, relative to `scripts/perf-lab`; delete `run/` before a new run).
- The app runs with `-XX:-UseTLAB` (exact counts) and every allocation hits a uprobe, so throughput
  of a profiled run (~1700 req/s) is meaningless.
- First use per libjvm build: `bpf-alloc.sh offsets` reads struct offsets with gdb (~1.5 min),
  cached in `~/.cache/bpf-alloc/`.
- If a run is interrupted, clean up processes/containers before the next one (qDup, quarkus-run.jar,
  bpftrace, pidstat/mpstat/vmstat, `scripts/infra.sh -d`). Do NOT `pkill -f <pattern>` from a shell
  command containing that pattern: it kills the shell itself; use a script file.

Standalone (any running HotSpot JVM, e.g. alloc-exp's `ValueAllocs`):
```bash
B=~/src/spring-quarkus-perf-comparison/scripts/perf-lab/scripts/bpf/bpf-alloc.sh
$B offsets <java-home> ~/.cache/bpf-alloc
sudo $B start <pid> /tmp/x ~/.cache/bpf-alloc [cpu]   # returns once attached (+500 ms settle)
$B perfmap <pid> /tmp/x                               # jcmd Compiler.perfmap, while the JVM is alive
sudo $B stop /tmp/x                                   # SIGUSR1 (freeze) + SIGINT, maps -> /tmp/x.raw
$B scopes <pid> /tmp/x                                 # SA: inlined frames/bci/line of each pc (JVM alive)
$B report /tmp/x                                      # /tmp/x.txt
```
Inlining at a site: `java -jar ~/tools/logc.jar -i compilation-<pid>.log > logc-i.txt`, then
`./inline-path.py logc-i.txt <compile id | method regex> '<callee regex>' [--children=N]`. The nmethod address
in `.scopes` matches `address='...'` of `<nmethod compile_id=...>` in the LogCompilation log.
async-profiler vs bpf: `./compare-bpf-ap.py <bpf .raw> <bpf requests> <ap .alloc.collapsed> <ap requests> --ap-captured <1 - skipped/total>`.
To trace from JVM start, start it with `-XX:+UnlockDiagnosticVMOptions -XX:+PauseAtStartup
-XX:PauseAtStartupFile=<f>`, attach, then delete `<f>`.

## 4. Findings and decisions

### CPUs in the VM
- Guest core/APIC ids `0, 9..31` are QEMU hotplug slot ids, not host CPUs: Incus with
  `limits.cpu=<count>` boots one vCPU (core 0) with `maxcpus` = host CPUs (32) and hot-plugs the rest
  into free slots highest first (31..9) (`/tmp/incus` source, `driver_qemu.go` `setCPUs`,
  `driver_qemu_machine.go` `maxCPUs`). With pinning (`limits.cpu=<list>`) the guest would get
  contiguous ids plus host-mirrored NUMA nodes.
- The guest cannot read `limits.cpu` (`/dev/incus/sock` exposes only `user.*`).
- Cache-line ping-pong between vCPU pairs (`~/tmp/c2c/c2c.c`): ~27 ns = same host CCX/L3, ~165-215 ns =
  different; which vCPUs share an L3 changes within seconds, so vCPUs float: no host affinity.
- Chosen layout (guest vCPUs, sizes as on bare metal): app 1-4, db 5-7, otel 8-10, load gen 11-13,
  first request 14, monitoring + bpftrace process 15, vCPU 0 free. Overridable via `CPUS_*` env.
  For real affinity: `incus config set <instance> limits.cpu=8-31` on the host (not done; user's call).

### BPF probe design (differs from alloc-exp, each point was hit on the real workload)
- **Single entry uprobe on `InstanceKlass::allocate_instance`**; the calling entry point
  (new_instance_C, Runtime1::new_instance, InterpreterRuntime::_new/read_flat_field/flat_array_load,
  store_value_type_fields_to_buf, allocate_value_types, Deoptimization::realloc_*) is found by walking
  the frame-pointer chain (libjvm built with `-fno-omit-frame-pointer`) and matching return addresses
  against absolute address ranges (nm -S + load bias, generated per pid by `bpf-alloc.sh start`).
- **No uretprobes**: alloc-exp's uprobe/uretprobe pairs crashed the app under G1
  (`frame::oops_do_internal: ShouldNotReachHere`, hs_err showed a frame pc in the `[uprobes]` page):
  HotSpot reads `last_Java_sp[-1]`, the slot the uretprobe hijacks, as the last Java frame's pc.
  alloc-exp only survives because it uses Epsilon GC.
- **Small integer keys** `@alloc[ctx_id, Klass*]`, `@c2_site[Klass*, pc]`, `@buf_site[Klass*, pc]`,
  names once per Klass in `@klass` (`has_key`). With 1 KB string keys, bpftrace's map dump at exit
  never finished on the real workload (GET_NEXT_KEY looped, 41 GB RSS) and raw files came out empty.
- **SIGUSR1 freeze** (`self:signal:SIGUSR1`) before SIGINT so maps are stable while printed.
- **Attach with `-p`**, not `-c`: uprobes then only fire in the target (Hyperfoil uses the same
  libjvm and is not slowed down), and `-c` splits the command on single spaces.
- **500 ms settle**: uprobes become effective up to ~130 ms after BEGIN/"Attached"; allocations in
  that window are counted as `@settle_skipped`, not attributed.
- C2 site pc = `*(last_Java_sp + 8)` (new_instance_blob frame = 2 words); store_buf caller pc =
  `last_Java_sp[17]` (18-word stub frame, verified on this build: resolves to Interpreter or nmethods).
- Validated against alloc-exp's gdb reference (300x1000 runs): cached-call 189,000 C2 / 103,936 ANY /
  3,948 INT; flat-field 189,000 C2 / 61,872 read_flat_field / 49,132 C1 (gdb: 190k/102k/4k and
  ~190k/62k/48k). 105 G1 GCs while traced: no crash.
- bpftrace 0.26 quirks: `str(p, n)` counts the NUL (use `n + 1`); `delete()` returns a value
  (`$r = delete(...)`); setting `max_strlen` breaks program loading; `strlen()` needs BTF (unusable).
- Known minor issue: uprobe programs are preemptible on this kernel and bpftrace's per-CPU scratch
  buffers are not; rare garbled names/pcs (a handful, shown as unresolved `0x...` sites).

### Harness issues found and fixed (spring-quarkus-perf-comparison)
- `helpers/requirements.yml` `ensure-jvm-opts` never applied `PROFILER_JVM_ARGS`
  (`read-state` without `${{}}`, `set-state` without `RUN.`); also affected jfr/flamegraph.
- `main.yml` Hyperfoil command used `2>&1 >log`: Hyperfoil's stderr warnings reached the qDup
  terminal while qDup read the exit code, and the run hung (also without bpf). Now `>log 2>&1`.
- Fedora's sudo (pam_systemd) emits OSC 3008 escape sequences on a tty, which hang qDup: the sudo'd
  bpf commands are piped through `| cat`.
- Ruled out as hang causes: starship PS2, long/multi-line commands, background jobs.

## 5. Results so far (`e2e-bpf-results/quarkus3-jvm-preview-vc.txt`)

quarkus3-jvm, `--enable-preview` + app built with release 28/preview, whole load traced:
- 377,083,268 instance allocations: C2 new_instance_C 95.2%, C1 4.4%, interpreter 0.3%,
  store_value_type_fields_to_buf 0.1% (354,833).
- `java.lang.Long` 1,228,582: C2 84% (OpenTelemetry `InternalServerAttributesExtractor.onStart`,
  `HttpCommonAttributesExtractor.onEnd`, Quarkus `HttpInstrumenterVertxTracer$AdditionalServerAttributesExtractor.onEnd`,
  Micrometer `VertxHttpServerMetrics` lambda), store_buf 14.7%.
- `java.lang.Integer` 960,033: C1 79% (!), store_buf 17%, C2 only 106.
- store_buf callers include C2 code: OTel `HttpServerAddressAndPortExtractor.extract`,
  `VertxUtil.extractRemoteHostPort`, `getHttpResponseStatusCode`, Hibernate
  `AbstractSharedSessionContract` lambda, `BigIntJdbcType$2.doExtract`.

## 6. Open questions / next steps

Session 2 status: item 3 is done (section 7). Item 2 has new data: the store_buf "compiled" callers are C1
code, and run-to-run tiering varies a lot (bpf-2: `BigIntJdbcType$2.doExtract` stayed C1, 2.8 Longs/req).
New items:
- 6. A bpf run with Java caller frames (e.g. `-XX:+PreserveFramePointer` + `ustack`, resolved with the perf
  map) if the compilation unit + inlined frames from SA are not enough.
- 7. async-profiler drops ~23% of allocation events under this load (`samples_skipped_total`), cause not
  established; and whether tiers need `cstack=vmx`: separate session, `AP-DROPPED-EVENTS-AND-CSTACK-CONTEXT.md`.
- 9. jfrconv collapsed output merges C1/C2/interpreted labels: separate session,
  `AP-JFRCONV-TIER-LABELS-CONTEXT.md`.
- 8. The lambda Long (`VertxHttpServerMetrics.responseEnd:268`, `sample::stop` through
  `Function<Timer, Long>`, result unused) is the only one of the four Long sites that is avoidable; it is
  avoidable by C2 only if `apply` gets inlined into its caller (it fails on "already compiled into a big
  method" / NodeCountInliningCutoff), or in Quarkus by not passing a value-returning method reference.


1. **Identity baseline**: run without `--with-preview --with-vc` (same `--with-prof-bpf`) and diff
   per (class, compilation unit) to tell *extra* boxes from moved ones (alloc-exp README section 3
   does this with JFR `--baseline`). Not done yet. A `--baseline` option in `alloc-report.py` would help.
2. Why are most `Integer` allocations in **C1** code (760k)? Methods stuck at tier 3 / deopt loops?
   Check with `-XX:+PrintCompilation` or JFR compilation events, and resolve C1 sites too (would need a
   C1 runtime stub frame-size like the C2 one; not implemented, only C2 and store_buf sites resolved).
3. Map the C2 `Long` sites and store_buf C2 callers to bytecode (async-profiler `cstack=vmx` or
   AllocAnalyzer `MATERIALIZED at <bytecode>`), and check whether they are value-class materializations.
4. Optional: host-side vCPU pinning for stable affinity; other runtimes (spring*) via `--runtimes`.
5. Optional: push the commits / open PRs only if the user asks.

## 7. Session 2: inlining, line numbers, async-profiler cstack=vmx (details: `e2e-bpf-results/LONG-SITES-AND-AP-VS-BPF.md`)

- **Long sites**: `attributes.put(...)` is inlined (down to `HashMap.putVal`/`newNode`) at all three
  OpenTelemetry sites; C2 buffers the scalarized Long inside the inlined `putVal` (bci 29 / 19) because it is
  stored into the erased `Object` field `HashMap$Node.value` of an escaping node: unavoidable, and allocated
  in the identity build too. The Micrometer lambda Long is returned through `Object` and discarded; it stays
  because `apply` (or `executeInContext`) is not inlined into its caller.
- **bpf line numbers**: `bpf-alloc.sh scopes` (SA, `PcScopes.java`, run in `bpf-stop` after detaching) adds tier,
  nmethod and the inlined frames with bci and line per C2 site / store_buf caller. Callers of the compilation
  unit are still not available from bpf.
- **async-profiler**: the existing `jfr` profiler got `--profiler-events/--profiler-args/--profiler-window load`
  and `--async-profiler-home`. 4.6 crashes JDK 28 on attach (use the local build, ≥ #1826); `jfrconv`
  collapsed output mixes up C1/C2 labels (use `JfrAllocCollapsed.java`); ~23% of events are dropped
  (`asprof metrics`, cause not established), roughly uniformly. 5x slower than bpf. Hotspots match bpf per request after correcting
  for the dropped fraction; differences come from JIT state (warm-up, EA, tiering), not the profilers.
- **`-XX:-UseTLAB --alloc 1`** posts essentially every allocation to JVMTI (geometric threshold ≤ 19 bytes);
  JVMTI skips compiler/non-Java threads and hidden-event states, includes arrays; async-profiler then drops
  ~23%. bpf counts every `allocate_instance` (only the first 500 ms after attaching are skipped).
- `inline-path.py` selectors: a compile id, a method regex (all compiles), or `0x<pc>` with `--log <LogCompilation
  log>` (compiles whose nmethod range contains the pc, e.g. a bpf return pc; warns on code-cache reuse) and
  shows `make_not_entrant`. `e2e-bpf-results/long-sites-inlining.sh` regenerates `long-sites-inlining.txt`.
- Harness notes: qDup `regex: "^/"` on a read-state did not match a path (used a shell test instead);
  `pkill -f` from a command line containing the pattern kills your own shell (happened again).
