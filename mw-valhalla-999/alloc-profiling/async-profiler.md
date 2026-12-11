# async-profiler runs

Every allocation with its mixed Java and HotSpot stack, so a bpf site can be traced back to the Java code and the
tier that ran it.

```sh
./run-benchmark.sh --variant <v> --mode ap-alloc
```

What the mode sets: `-XX:-UseTLAB`; harness `--profiler jfr --profiler-events alloc
--profiler-args "--alloc 1 --cstack vmx --chunksize 100g" --profiler-window load`;
`--async-profiler-home $ASYNC_PROFILER_HOME`. Output under `<run dir>/harness/target-host/`:
`jfr.<runtime>-<iteration>.jfr`, `.alloc.collapsed` (from `JfrAllocCollapsed.java`) and `.alloc.txt` (from
`ApAllocReport.java`, same layout as the bpf report), both in the harness's `scripts/async-profiler/`.

## Things to know

- async-profiler 4.6, the release the harness downloads, crashes JDK 28 on attach. Use a local build that has the
  JDK 28 fixes (#1826 or later) in `~/src/async-profiler/build`.
- With `-XX:-UseTLAB --alloc 1` essentially every allocation is posted to JVMTI; JVMTI skips compiler and other
  non-Java threads, and includes arrays.
- About 23% of the events are dropped, roughly uniformly (`asprof metrics` before `asprof stop` is in the run log;
  the cause is not established). Correct counts by the captured fraction before comparing with bpf.
- `jfrconv`'s collapsed output mixes up C1 and C2 frame labels: read the JFR with `JfrAllocCollapsed.java`.
- The harness's `--profiler-window steady` for async-profiler means 10 s, starting 10 s after the load generator
  starts, which is still inside the warm-up.
- Hotspots match bpf per request once the dropped fraction is accounted for; remaining differences come from JIT
  state (warm-up, escape analysis, tiering), not from the profilers.

Open threads: [context/AP-DROPPED-EVENTS-AND-CSTACK-CONTEXT.md](../context/AP-DROPPED-EVENTS-AND-CSTACK-CONTEXT.md)
and [context/AP-JFRCONV-TIER-LABELS-CONTEXT.md](../context/AP-JFRCONV-TIER-LABELS-CONTEXT.md).
