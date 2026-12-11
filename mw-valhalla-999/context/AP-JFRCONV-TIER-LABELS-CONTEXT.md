# Context: async-profiler collapsed output mislabels C1 / C2 / interpreted frames

Read this first in a new session. Goal: decide whether the tier mislabelling seen in async-profiler's
collapsed (and flame graph) output is a bug that could/should be fixed in async-profiler, and if so, how
(issue / patch upstream: only prepare, don't open or push anything unless asked).

## Background

Found while profiling allocations of boxed classes (value classes with `--enable-preview`) in the
spring-quarkus-perf-comparison benchmark (`../archive-2026-12-boxed-allocs/E2E-BPF-SESSION-CONTEXT.md` section 7 (how-to now in `../alloc-profiling/async-profiler.md`),
`../results/2026-12-boxed-allocs/LONG-SITES-AND-AP-VS-BPF.md` section 4). Recording: `asprof -e alloc --alloc 1 --cstack vmx`
(mixed stacks: Java frames typed Interpreted / C1 compiled / JIT compiled (C2) / Inlined, plus the HotSpot
C++/stub frames), JFR output, JVM with `-XX:-UseTLAB`.

## Symptom

`jfrconv --alloc --lines --dot -o collapsed <rec>.jfr out.collapsed` printed stacks that cannot exist:
- `Runtime1::new_instance` (C1 runtime entry) below a Java frame labelled `_[j]` (C2): 2,537,524 events,
  78.6% of all C1 allocations in run ap-1.
- `OptoRuntime::new_instance_C` (C2 runtime entry) below a frame labelled `_[1]` (C1): 179,913 events.
- Small case (alloc-exp, `ValueAllocs cached-call 3`): `java.util.regex.Pattern.atom:2499_[1] >
  Pattern.newSlice:3715_[i] > new_instance_blob (C2 runtime) > OptoRuntime::new_instance_C`. The inlining of
  `newSlice` (181 bytes) is only possible in the C2 compile of `atom` (LogCompilation shows both a level 3
  and a level 4 compile of `Pattern::atom`).

The JFR file itself is correct: reading it with `JfrReader` and printing each (stack trace, class) with the
recorded per-frame types (`spring-quarkus-perf-comparison/scripts/perf-lab/scripts/async-profiler/JfrAllocCollapsed.java`)
gives consistent stacks (0 mismatches between the tier of the frame and the runtime entry below it).

## Cause (from reading the code, async-profiler 642ab2e)

The converter builds a flame graph tree and merges the tier variants of a frame:
- `src/converter/one/convert/FlameGraph.java` `addChild`: `TYPE_INTERPRETED`, `TYPE_INLINED` and
  `TYPE_C1_COMPILED` frames go into the child keyed `(title, TYPE_JIT_COMPILED)`, only incrementing the
  counters `interpreted`, `inlined`, `c1`.
- `src/converter/one/convert/Frame.java` `getType()`: the label of the merged node is a vote:
  inlined if `inlined * 3 >= total`, else C1 if `c1 * 2 >= total`, else interpreted if `interpreted * 2 >= total`,
  else the key's type (JIT).
- `printFrameCollapsed` prints `FRAME_SUFFIX[frame.getType()]`, so every stack through that node gets the
  majority label. Same structure in the C++ flame graph used by `asprof -o collapsed/flamegraph` directly:
  `src/flameGraph.cpp` (~line 94, `_inlined`, `_c1_compiled`, `_interpreted` counters).

Probably intentional for the HTML flame graph (one box per method per position, colour by majority), but
in collapsed text it silently changes per-stack information, and with `cstack=vmx` the tier is often the
point of the recording.

Also worth checking: `JfrConverter.getMethodName` caches names by method id only (ignores the frame type
passed to `resolveMethodName`); harmless for Java vs native as long as a method id is never both.

## What to do

1. Reproduce small: alloc-exp (`alloc-exp/`, `scripts/build.sh`), e.g.
   `java --enable-preview -XX:-UseTLAB -XX:+UnlockExperimentalVMOptions -XX:+UseEpsilonGC -Xmx6g -XX:CompileCommand=quiet -XX:CompileCommand=dontinline,ValueAllocs::id -agentpath:~/src/async-profiler/build/lib/libasyncProfiler.so=start,event=alloc,alloc=1,cstack=vmx,file=ca.jfr -cp alloc-exp/build/classes ValueAllocs cached-call 3`
   then compare `jfrconv --alloc -o collapsed` with `JfrAllocCollapsed.java` (run with
   `java -cp ~/src/async-profiler/build/jar/jfr-converter.jar JfrAllocCollapsed.java in.jfr out`). Ideally build
   a test where one method runs both as C1 and C2 code at the same stack position, and maybe a non-allocation
   case (cpu with `features=mixed`) to show it is not alloc-specific.
2. Check `asprof ... -o collapsed` (C++ path) and `-o flamegraph`/`tree`, `jfrconv -o pprof/otlp/heatmap`.
3. Look upstream (async-profiler issues/discussions, git log of FlameGraph.java/Frame.java) for whether the
   merge is documented/intended.
4. Possible fixes: key collapsed output by (title, type) (no merging) at least when frame types are shown;
   or keep merging in the HTML but not in text output; or an option. Measure the impact on output size.

## Environment

isx VM (Fedora 45, 24 vCPUs). JDK `~/src/jdk/build/release-linux-x86_64/images/jdk` (28-internal, Valhalla /
JEP 401). async-profiler `~/src/async-profiler` (642ab2e, built in `build/`; release 4.6 crashes this JDK on
attach, the local build has #1826). Data: `~/e2e-runs/ap-1/target-host/jfr.quarkus3-jvm-0.jfr` (1.7 GB, 14 chunks)
and `jfr.quarkus3-jvm-0.jfr.alloc-lines.collapsed` (the jfrconv output with the wrong labels),
`exact.collapsed` (JfrAllocCollapsed output); `ap-report.txt` "Consistency" section counts the mismatches.
Local commits are fine; don't push or open issues/PRs unless asked.
