# Conventions

How this folder stays easy to pick up after weeks away. Each rule says what enforces it; a rule that needs
someone to remember it is the exception, and is marked **manual**.

`tools/check.sh` runs the automated checks. It runs:

- on every commit that touches `mw-valhalla-999/`, through a pre-commit hook that `build.sh` and
  `run-benchmark.sh` install the first time they run (skip once with `git commit --no-verify`; opt out with
  `MW_NO_HOOK=1`);
- on every push, in CI (`.github/workflows/mw-valhalla-999.yml` at the colata root);
- as warnings at the start of every `build.sh` and `run-benchmark.sh`;
- on demand: `make check` or `tools/check.sh`.

## Layout

| Rule | Enforced by |
| --- | --- |
| The root holds only `README.md`, `AGENTS.md`, `CONVENTIONS.md`, `Makefile`, the three entry scripts, `.ignore` and the listed folders | `check.sh` (root allow-list) |
| Finished or superseded work moves to `archive-<yyyy-mm>-<topic>/`, never deleted, each with an `AGENTS.md` telling agents to skip it | `check.sh` (archive `AGENTS.md`) |
| Close an investigation the same way every time: `results/<yyyy-mm>-<topic>/README.md` with the answer, its context file to an archive folder, a row in README's Past investigations | **manual**, prompted by `AGENTS.md` and by `check.sh`'s Status check |
| Relative links in Markdown point to files that exist | `check.sh` (`CheckLinks.java`) |

## Code

| Rule | Enforced by |
| --- | --- |
| Parsing, analysis and reports are Java single-file programs run on JDK 25; JSON goes through jjq | `check.sh` (no Python except the gdb script; Java tools compile) |
| Shell only orchestrates; scripts use `set -euo pipefail` and pass shellcheck | `check.sh` (shellcheck at warning level) |
| Every entry point answers `--help`, and its header says what it does | `check.sh` (`--help` of the three entry points) |
| Tools have tests: golden files for reports, stub harness and fake checkouts for the scripts | `check.sh` runs `tools/test.sh` |
| A Python script that is ported keeps its golden output in `tools/test/fixtures/` before it is archived | **manual**, once per port |
| Delete commented-out code instead of keeping it; git history has it | **manual** (review) |

## Builds and runs

| Rule | Enforced by |
| --- | --- |
| Builds never change your checkouts in `~/src`: Hibernate and Quarkus build in worktrees under `$WORKTREES`; a change made by hand in a worktree stops the build | `build.sh` (`ensure_worktree`) |
| A build fails when it is not what the variant asked for: versions, preview class files, value/identity classes | `build.sh` verify step |
| A run uses the libraries of its own variant | `run-benchmark.sh` (Quarkus BOM must reference the variant's Hibernate version) |
| Every run is recorded: SHAs of every repo, the exact harness command, how it ended | `run-benchmark.sh` writes `run.json` |
| Every run is bounded in time and cleans up after itself | `run-benchmark.sh` (limit from recent runs) and `tools/cleanup.sh` |
| Raw data (hprof, jfr, bpf `.raw`, perf maps, logs, files over 5 MB) stays in `~/e2e-runs`, never in git | `check.sh` |
| Heap dumps are deleted after their stats are taken | `run-benchmark.sh` (unless `--keep-hprof`) |
| Prune `~/e2e-runs` once a study's results are written | **manual** |

## Measurements

| Rule | Enforced by |
| --- | --- |
| Compare two variants that differ in one thing | `compare.sh` warns about any other difference (Quarkus, JDK, harness, preview flags, env, mode, window) |
| Throughput and RSS come from `perf` runs only | `compare.sh` reads them only from `perf` runs |
| Run three or more `perf` runs per variant and treat a difference inside the run-to-run spread as noise | `compare.sh` marks each difference within or outside the spread; the number of runs is **manual** |
| Allocations are per request, over a stated window (steady by default for Epsilon) | `compare.sh` divides by the window's Hyperfoil requests |
| A profiler change is validated on `alloc-profiling/alloc-exp` (known answers) before it is trusted on the benchmark | **manual** |

## Sessions

| Rule | Enforced by |
| --- | --- |
| `README.md` Status is updated whenever results or context notes change | `check.sh` fails when the Status date is older than the last change to `results/` or `context/` |
| Each open thread has a handoff note in `context/` | **manual**, prompted by `AGENTS.md` |
| Commit and push at the end of a session; unpushed work on a VM is lost with the instance | **manual**, prompted by `AGENTS.md` |
