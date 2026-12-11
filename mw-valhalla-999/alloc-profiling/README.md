# Allocation profiling

Three methods, used in this order. Each narrows the question to what the previous one flagged, so the slow runs
stay targeted. Every method runs through `run-benchmark.sh` and is compared with `compare.sh`.

| Step | Mode | Answers | Cost | How-to |
| --- | --- | --- | --- | --- |
| 1 | `epsilon` | Which classes are allocated more or less, per request | Normal speed, big heap | [epsilon.md](epsilon.md) |
| 2 | `bpf` | Which HotSpot entry point (C2, C1, interpreter, buffering stubs) and which compiled site allocates | App much slower; VM only | [bpf.md](bpf.md) |
| 3 | `ap-alloc` | The Java stack, with tiers, behind a site | About 5x slower than bpf | [async-profiler.md](async-profiler.md) |

Then, for a C2 site: why the allocation is there, from the inlining tree of the compilation that contains it.
Run with `--log-compilation`, then:

```sh
java -jar ~/tools/logc.jar -i <run dir>/compilation-<pid>.log > logc-i.txt     # logc.jar: jdk/src/utils/LogCompilation
java alloc-profiling/tools/InlinePath.java logc-i.txt <compile id | method regex | 0x<pc>> '<callee regex>' \
    [--children[=N]] [--log <run dir>/compilation-<pid>.log]
```

## What lives here

| Path | What it is |
| --- | --- |
| `heapdump-stats.sh` | heap dump → per-class instance counts with JOL; `run-benchmark.sh --mode epsilon` calls it |
| `tools/InlinePath.java` | the part of a C2 inlining tree that leads to given callees |
| `alloc-exp/` | micro benchmark with known answers, to validate a profiler before using it on the benchmark ([README](alloc-exp/README.md)) |

The bpf probe, the async-profiler integration and their report tools live in the harness
(`spring-quarkus-perf-comparison/scripts/perf-lab/scripts/{bpf,async-profiler}/`), because they run on the target
host inside the harness's run.

## Rules of thumb

- Allocation counts are per request. Each run's Hyperfoil `all.json` gives the requests; the window says which
  phases count (`steady`: the 30 s load phase; `load`: warm-up and load).
- Warm-up is full of C1 and interpreter code. The last study's extra boxes were C1 transients
  ([results/2026-12-boxed-allocs](../results/2026-12-boxed-allocs/README.md)), so look at the steady window first.
- Run-to-run JIT variation is large (1,563 to 1,729 allocations per request between identity runs in the last
  study). Compare several runs per variant and only trust differences larger than that spread.
- Throughput and RSS of profiled and Epsilon runs mean nothing; take them from `perf` runs.
