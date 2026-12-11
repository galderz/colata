# mw-valhalla-999

Helps Quarkus and Hibernate ORM adopt value classes ([JEP 401](https://openjdk.org/jeps/401)) and measures what a
change does to the [spring-quarkus-perf-comparison](https://github.com/galderz/spring-quarkus-perf-comparison)
benchmark: throughput, RSS, and allocations of the affected types. Everything here runs without an AI agent;
agents follow `AGENTS.md`.

## Status (updated 2026-12-11)

- The folder was reorganised on 2026-12-11 (branch `mw-valhalla-999-reorg`). What was planned, what was done and
  what still needs a real run is in [context/2026-12-reorg.md](context/2026-12-reorg.md): read it before the first
  real study, and debug against it if a build or run fails.
- Last investigation, closed: the extra boxed allocations seen with value classes were temporary C1 allocations
  ([results/2026-12-boxed-allocs](results/2026-12-boxed-allocs/README.md)).
- Next: make selected Hibernate types value classes and compare against `baseline` (first real study).

## Prerequisites

| What | Where (defaults in `config/defaults.env`) |
| --- | --- |
| Snapshot JDK (Valhalla) | `~/src/jdk` on branch `topic.mw-valhalla` of `galderz/jdk`; built here with `CONF=release make configure images` → `JAVA_28_HOME` |
| Released JDK 25 | `JAVA_25_HOME` (runs Gradle, the Quarkus maven plugin build and every tool in `tools/`) |
| Hibernate ORM | `~/src/hibernate-orm` (your branches with value-class changes, committed) |
| Quarkus | `~/src/quarkus` |
| Quarkus quickstarts | `~/src/quarkus-quickstarts` (only `hibernate-orm-quickstart`, for build verification) |
| Benchmark harness | `~/src/spring-quarkus-perf-comparison`, branch `topic.mw-valhalla-reorg` (Epsilon mode, Java reports) |
| async-profiler | `~/src/async-profiler/build` (local build; release 4.6 crashes JDK 28 on attach) |
| Tools | git, Maven (downloads jjq and jol-cli once), shellcheck; bpftrace, gdb and sudo for bpf mode (VM only) |

`./build.sh --check` reports what is missing.

## Commands

```sh
# 1. snapshot JDK (only when the JDK changes)
CONF=release make configure images

# 2. libraries for a variant (config/variants/<name>.env); ~/.m2 holds one variant at a time
./build.sh --variant baseline

# 3. runs (each writes ~/e2e-runs/<yyyymmdd-hhmm>-<variant>-<mode>-<n>/)
./run-benchmark.sh --variant baseline --mode perf --runs 3          # throughput, RSS (bare metal)
./run-benchmark.sh --variant baseline --mode epsilon                # allocations per class per request (load phase)
./run-benchmark.sh --variant baseline --mode bpf --env vm            # exact counts per entry point and site
./run-benchmark.sh --variant baseline --mode ap-alloc                # Java + HotSpot stacks per allocation

# 4. the change: build it, run the same modes
./build.sh --variant hib-vc-entitykey
./run-benchmark.sh --variant hib-vc-entitykey --mode perf --runs 3

# 5. compare: compare.md (copy into results/) and compare.html (charts, filterable tables)
./compare.sh --a ~/e2e-runs/*-baseline-perf-* --b ~/e2e-runs/*-hib-vc-entitykey-perf-*

# checks (also run by the pre-commit hook and by CI on every push)
make check
```

Every script answers `--help`. Allocation profiling, in order Epsilon → bpf → async-profiler, is explained in
[alloc-profiling/README.md](alloc-profiling/README.md). Build pitfalls and their fixes are in
[build-support/BUILD-LEARNINGS.md](build-support/BUILD-LEARNINGS.md).

## Map

| Path | What it is |
| --- | --- |
| `build.sh` | Hibernate + Quarkus for one variant, in worktrees, then verified |
| `run-benchmark.sh` | runs of the benchmark harness: `perf`, `epsilon`, `bpf`, `ap-alloc` |
| `compare.sh` | Markdown and HTML report comparing the runs of two variants |
| `Makefile` | snapshot JDK, reproducers (`make run CLASS=ParentInfoValue PREVIEW=true`), `make check` |
| `config/` | variants (what is built and run) and environments (CPU layout, time limit, Epsilon heap) |
| `build-support/` | helpers for `build.sh`, the verification app, `BUILD-LEARNINGS.md` |
| `alloc-profiling/` | Epsilon, bpf and async-profiler how-tos, `heapdump-stats.sh`, `InlinePath.java`, the `alloc-exp` micro benchmark |
| `tools/` | shared shell, Java tools, `check.sh` (conventions), `test.sh` (tests), `cleanup.sh` |
| `results/` | committed reports, one folder per investigation |
| `context/` | handoff notes for open threads (agents read these; so can you) |
| `reproducers/` | standalone Java reproducers |
| `archive-*/` | finished or superseded work, reference only |
| `CONVENTIONS.md` | how this folder stays tidy, and what enforces each rule |

## Past investigations

| When | Question | Answer | Where |
| --- | --- | --- | --- |
| 2026-12 | Are boxed types allocated more often when they are value classes? | Only temporarily: the extra boxes come from C1-compiled code reading flattened fields during warm-up | [results/2026-12-boxed-allocs](results/2026-12-boxed-allocs/README.md) |
| 2026-04 to 2026-08 | Early experiments: custom Hibernate/Quarkus builds, JOL layouts, Epsilon comparisons | Superseded by the current build and run scripts | `archive-2026-08-early-investigation/` |
