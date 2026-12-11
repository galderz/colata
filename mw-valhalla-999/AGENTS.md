# mw-valhalla-999: agent rules

This folder helps Quarkus and Hibernate adopt value classes (JEP 401) and measures the impact with the
spring-quarkus-perf-comparison benchmark. Read `README.md` first: it has the commands, the folder map and the
current status. `CONVENTIONS.md` lists the practices and what enforces each one.

Pi loads this file when it is started in this folder or below. Start agents here, not at the colata root.

## Skip

- `archive-*/` holds finished or superseded work, kept for reference. Do not read, search or edit anything there
  unless the user names that folder or a file in it. Exclude it when searching, e.g.
  `grep -r --exclude-dir='archive-*' ...`; `rg` skips it by default (`.ignore`).

## Where things are

- Entry points: `build.sh`, `run-benchmark.sh`, `compare.sh`, and the `Makefile` (snapshot JDK:
  `CONF=release make configure images`; reproducers: `make run CLASS=...`).
- Settings: `config/variants/`, `config/envs/`. Helpers: `build-support/`, `tools/`.
- Allocation profiling: `alloc-profiling/` (Epsilon, bpf, async-profiler; read its README first).
- Repo checks and Java tools: `tools/`. Committed reports: `results/`. Handoff notes for open threads: `context/`.

## Rules

- Write parsing, analysis and reporting code in Java: single-file programs run with
  `"$JAVA_25_HOME/bin/java" -cp "$(tools/jjq.sh)" File.java`. Use jjq (`io.hyperfoil.tools:jjq-core`) for JSON.
  Do not write new Python. The only exception is gdb scripts, which must be Python.
- Use shell only for orchestration: calling tools in order, no parsing logic beyond a line.
- Every step must be runnable by a person from the commands in `README.md`. No agent-only steps.
- Never commit raw data (hprof, jfr, bpf `.raw`, perf maps, logs). Raw data lives in `~/e2e-runs/<run>/`;
  commit text summaries under `results/<investigation>/`.
- Never `git reset --hard`, `git clean` or check out over uncommitted work in `~/src/jdk`, `~/src/hibernate-orm`,
  `~/src/quarkus` or `~/src/spring-quarkus-perf-comparison`. Stop and ask.
- Make Hibernate and Quarkus changes in `~/src/hibernate-orm` / `~/src/quarkus` and commit them: `build.sh` builds
  committed state only, in worktrees under `$WORKTREES` that it owns. Never edit those worktrees.
- Stop leftover benchmark processes with `tools/cleanup.sh`, never with `pkill -f` typed on a command line.
- Throughput and RSS come from `perf` runs only; profiled and Epsilon runs distort both.
- Run `tools/check.sh` before every commit and fix what it reports.
- When an investigation closes, follow the "Close an investigation" rule in `CONVENTIONS.md`.
- At the end of a session: update the Status section of `README.md` (date and next step), update or add a file in
  `context/`, run `tools/check.sh`, commit, and tell the user what is not pushed.
