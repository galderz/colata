# Epsilon runs

Epsilon GC never frees memory, so a heap dump holds every object allocated before it. Two dumps, at the start
and at the end of a window, give the instances allocated in between; divided by the requests served in that
window, that is allocations per request per class.

```sh
./run-benchmark.sh --variant <v> --mode epsilon --window steady    # the 30 s load phase only (default to start with)
./run-benchmark.sh --variant <v> --mode epsilon --window load      # from before warm-up to the end of the load
./compare.sh --a ~/e2e-runs/*-<a>-epsilon-* --b ~/e2e-runs/*-<b>-epsilon-*
```

What happens:

1. The app runs with `-XX:+UseEpsilonGC -XX:+ExitOnOutOfMemoryError -Xmx$EPSILON_HEAP` (from `config/envs/`).
2. The harness (branch `topic.mw-valhalla-reorg`, `--profiler epsilon`) takes the first dump with
   `jcmd <pid> GC.heap_dump -all`: in the pause between warm-up and load (`steady`), or once the app has started
   (`load`). It takes the second dump right after the load. Dumps are written into the run directory:
   `epsilon.<runtime>-<iteration>.start.hprof` and `.end.hprof`.
3. `run-benchmark.sh` runs `heapdump-stats.sh` on each dump (`jol-cli heapdump-stats`, every class, not only the
   first 30) and deletes the dumps unless `--keep-hprof`.
4. `compare.sh` subtracts start from end per class, merges arrays of any length into `<type>[]`, and divides by
   the requests of the window from Hyperfoil's `all.json`.

## Sizing the heap

The heap has to hold warm-up and load. Measure once: run with `--keep-hprof` and a generous `EPSILON_HEAP`, look
at the size of the end dump, add a margin, and set `EPSILON_HEAP` in the environment file. If the heap runs out
anyway, `ExitOnOutOfMemoryError` stops the JVM right away (after any dump) instead of leaving it half alive, and
the run's time limit ends the harness.

## Things to know

- HotSpot does not overwrite an existing dump file ("Unable to create ...: File exists"); every run uses its own
  folder, so this cannot happen any more.
- `jcmd GC.heap_dump` and `GC.class_histogram -all` both work under Epsilon (checked on JDK 25). The histogram
  gives the same per-class instance counts without writing a dump; if it matches JOL on a real run, it could
  replace the multi-GB dumps.
- JOL's SIZE columns simulate the layout of the JDK that runs JOL (JDK 25), not the snapshot JDK. Only the
  INSTANCES column is used.
- Value objects that stay flattened or scalarized never reach the heap and so never show up: Epsilon counts
  exactly the heap allocations the value-class work is about.
- The pre-reorg Epsilon runs took one dump at OutOfMemoryError in a 512 MB heap. That dump mixed startup with an
  unknown share of the load and could not be normalized per request; those numbers are not comparable with
  these.
