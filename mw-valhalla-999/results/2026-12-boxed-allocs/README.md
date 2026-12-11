# 2026-12: extra boxed allocations with value classes

**Question.** With `--enable-preview`, `java.lang.Integer`, `Long` and `Boolean` are value classes. Epsilon heap dumps
of the quarkus3-jvm benchmark showed more of them than in identity runs. Where do the extra allocations come from?

**Answer.** They are temporary C1 allocations. Most extra boxes are allocated by C1-compiled code reading flattened
`Integer`/`Boolean` fields, code that runs during warm-up before C2 takes over; the C2 sites mostly moved rather than
multiplied. The investigation is closed. A steady-state measurement (load phase only, now
`run-benchmark.sh --mode epsilon --window steady`) is the direct way to confirm it if it ever matters again.

| File | What it holds |
| --- | --- |
| [IDENTITY-VS-VALUE-ALLOCS.md](IDENTITY-VS-VALUE-ALLOCS.md) | the full report: setup, per-request table, causes, next steps |
| [LONG-SITES-AND-AP-VS-BPF.md](LONG-SITES-AND-AP-VS-BPF.md) | the `Long` sites, inlining, async-profiler against bpf |
| `*.txt` | per-run reports and diffs the two reports quote |
| `apply-compilations.sh`, `long-sites-inlining.sh` | how two of the `.txt` files were made; they use pre-reorg paths (`inline-path.py`, now `alloc-profiling/tools/InlinePath.java`) |

Raw data was in `~/e2e-runs/` on the VM instance and is not committed. Session notes:
`archive-2026-12-boxed-allocs/`.
