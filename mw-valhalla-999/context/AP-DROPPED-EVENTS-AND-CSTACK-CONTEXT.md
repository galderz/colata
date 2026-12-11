# Context: async-profiler drops ~23% of allocation events; tier information per cstack mode

Read this first in a new session. Two questions, investigate all ramifications, with proof:
1. **Why does async-profiler drop ~23% of the allocation events** in the e2e benchmark? Nothing is
   established yet. The previous session wrote "lock contention" based on code reading only; that is a
   hypothesis, not a finding.
2. **Is the interpreter / C1 / C2 information really only available with `cstack=vmx`?** In theory the
   compilation level is known whatever stack walker is used.

## Background

Profiling allocations of boxed classes (value classes, `--enable-preview`) in spring-quarkus-perf-comparison
(quarkus3-jvm, 4 app vCPUs, many threads: vert.x event loops, executor workers, Hibernate/Agroal, OTel).
See `../alloc-profiling/async-profiler.md` (how to run; history in `../archive-2026-12-boxed-allocs/E2E-BPF-SESSION-CONTEXT.md` section 7) and `../results/2026-12-boxed-allocs/LONG-SITES-AND-AP-VS-BPF.md`.
Recording: `asprof start -e alloc --alloc 1 --cstack vmx [--chunksize 100g] -o jfr -f x.jfr <pid>` on a JVM
with `-XX:-UseTLAB` (every allocation takes the runtime path and is posted to JVMTI `SampledObjectAlloc`),
attached after startup, stopped after the load. `./run-benchmark.sh --variant <v> --mode ap-alloc`
(pre-reorg: `run-benchmark-vm.sh --with-preview --with-vc --with-prof-ap-alloc`) does all of it (~5.5 min); `asprof metrics` is logged before `asprof stop` in the run log.

## Observations so far

| run | samples_total | samples_skipped_total | recorded events | notes |
|---|---|---|---|---|
| ap-1 | (not logged) | (not logged) | 80,878,326 | default chunksize (14 JFR chunks); `Fruit` 8.10/req vs exact 10 |
| ap-2 | 104,895,325 | 24,224,336 (23.1%) | 80,671,000 | `--chunksize 100g` (1 chunk); `Fruit` 7.56/req vs exact 10 |

- The loss is roughly uniform across classes: objects allocated exactly N times per request come out at
  0.76-0.77 N in ap-2, equal to the overall recorded fraction 0.769. Exact counts come from the bpf profiler
  (`Fruit`, `FruitDTO` 10.000/req), see `compare-bpf2-ap2.txt`.
- Single thread (alloc-exp `ValueAllocs cached-call 20`, Epsilon GC, histogram = ground truth): 19,914,304
  of 19,991,541 Integers recorded with the default chunk size (3 chunk switches, 0.39% lost); 19,992,913 of
  19,993,172 with `chunksize=100g` (the 259 missing are JDK startup allocations before the agent).
  Whether chunk-switch losses are counted in `samples_skipped_total` is unknown.
- Error frames (stack walk failures are recorded, not dropped): in ap-2 only 13 distinct stacks with
  `break_compiled`, 17,016 events; no `unknown_nmethod`, `no_Java_frame`, `truncated`.

## Code facts (async-profiler 642ab2e, `~/src/async-profiler`)

- `samples_skipped_total` = `_failures[-ticks_skipped]` (`Profiler::writeMetrics`, profiler.cpp ~1225).
  It is incremented in `Profiler::recordSample` (profiler.cpp ~403) when `RateLimit::allow` fails (disabled
  unless `--ratelimit`; `_rate_limit` defaults to -1) or when `Profiler::tryLock(tid)` fails on 3 of the 16
  `_locks` (index from a hash of the tid, then +1, +2); also in `recordExternalSample(s)` (~494, ~510), not
  used by the JVMTI allocation path.
- The lock is held during the stack walk (`StackWalker::walkVM`), `_call_trace_storage.put` and
  `_jfr.recordEvent` (which can flush a buffer to the file).
- JVMTI side (JDK `src/hotspot/share/gc/shared/memAllocator.cpp` `notify_allocation_jvmti_sampler`,
  `runtime/threadHeapSampler.cpp`): with interval 1 the geometric threshold is 1..19 bytes, so essentially
  every object is posted; `JvmtiExport::post_sampled_object_alloc` skips compiler / non-Java threads,
  `should_hide_jvmti_events()` states and value objects without `can_support_value_objects`. Those are not
  counted by async-profiler at all (they never reach `recordSample`), so they are not part of the 23%.

## Hypotheses to test (prove or rule out each)

1. **Lock contention / preemption in `recordSample`**: a thread holding one of the locks is preempted
   (4 vCPUs, many runnable threads) or slow (deep mixed stacks, JFR buffer flush), others hashing to the
   same 3 locks give up. Proof ideas: bpftrace uprobes on `libasyncProfiler.so` (`Profiler::recordSample`
   entry/return, `SpinLock::tryLock` or the inlined code path; count failures per lock index and measure
   hold times), or a debug build with per-reason counters; vary the number of app threads / vCPUs and see if
   the drop rate follows.
2. **Stack walking failures** (suggested by the user): glibc functions with hand-written / inlined assembly
   (as on RHEL) without usable unwind info, so the native part of the walk fails unless DWARF info / debug
   symbols are installed. Check whether a failed walk drops the event or records an error frame (see above:
   error frames are recorded; confirm), compare `cstack` modes (`vmx`, `vm`, `fp`, `dwarf`, `no`) for drop
   rate, install `glibc-debuginfo` (Fedora: `dnf debuginfo-install glibc`) and kernel symbols, and see if
   anything changes. The system is Fedora 45, glibc 2.44-2.fc45, kernel 7.3.5 (VM kernel, not from an RPM),
   `kptr_restrict` 0, `perf_event_paranoid` 2 (the harness sets 1 when it configures async-profiler).
3. **JFR writing**: chunk switches (proved to lose events on a single thread), buffer flushes under the lock.
4. Anything else in `recordSample` / `ObjectSampler::recordAllocation` (e.g. `GetClassSignature` failing,
   call trace storage full: check `asprof metrics` / the status output for other counters).

## Question 2: tier information per cstack mode

Quick check done in the previous session (alloc-exp `ValueAllocs`, JFR, frame types printed by
`JfrAllocCollapsed.java`): with `event=alloc` and no cstack option, `cstack=vm`, `cstack=fp`,
`cstack=dwarf`, every Java frame is labelled JIT compiled (`_[j]`), even interpreted ones and the C1 frames
that `cstack=vmx` labels `_[1]`; no native frames, no inlined marker (a `fresh` run had 1,452,494 Java frames,
all `_[j]`). Only `cstack=vmx` (= `vm` + `features=mixed`) gave `_[0]`/`_[1]`/`_[j]`/`_[i]`.
Code reading: in `Profiler::recordSample` (profiler.cpp ~439-459), allocation events without
`features.mixed` take `getJavaTraceJvmti` (JVMTI `GetStackTrace`: method + location only) unless the
TLAB-hook engine (`--tlab`, `alloc_tracer`) is used, which calls `walkVM` with no features; in `walkVM`,
`details = event_type <= MALLOC_SAMPLE || features.mixed` gates the C1/inlined labels (stackWalker.cpp ~248,
~349, ~363). So for allocation events, tiers seem to need `features=mixed`; for CPU/wall events `details` is
true without it. To verify properly: test every mode incl. `features=mixed` with `cstack=fp/dwarf`, `--tlab`,
cpu/wall events; check whether JVMTI `GetStackTrace` could give the level (it cannot by spec, but async-profiler
could look up the nmethod) and whether the "vm" walker without mixed has the level available but drops it.

## Data and environment

isx VM (Fedora 45, 24 vCPUs, 58 GB). JDK `~/src/jdk/build/release-linux-x86_64/images/jdk` (28-internal,
Valhalla). async-profiler `~/src/async-profiler` 642ab2e built in `build/` (release 4.6 crashes this JDK on
attach). Raw data: `~/e2e-runs/ap-1`, `~/e2e-runs/ap-2` (JFR, collapsed stacks, run.log with `asprof metrics`),
`~/e2e-runs/bpf-2` (exact counts for comparison). Scripts: `../archive-2026-12-boxed-allocs/compare-bpf-ap.py`,
`spring-quarkus-perf-comparison/scripts/perf-lab/scripts/async-profiler/{JfrAllocCollapsed.java,ap-alloc-report.py}`.
Clean up benchmark processes between runs (`../run-support/cleanup.sh`; see `../alloc-profiling/bpf.md`; never `pkill -f` a
pattern that appears in your own command line). Local commits are fine; don't push or open issues/PRs unless asked.
