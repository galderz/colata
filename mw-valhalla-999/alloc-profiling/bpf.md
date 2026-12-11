# bpf runs

Exact counts of instance allocations per HotSpot entry point (C2 `new_instance_C`, C1 `Runtime1::new_instance`,
interpreter, value buffering stubs `store_value_type_fields_to_buf` and `buffer_value_args`, deoptimization) and
per compiled site, from bpftrace uprobes on libjvm.

```sh
./run-benchmark.sh --variant <v> --mode bpf --env vm --log-compilation
./compare.sh --a ~/e2e-runs/*-<a>-bpf-* --b ~/e2e-runs/*-<b>-bpf-*        # adds AllocDiff from the harness
```

The probe and its reports live in the harness: `scripts/perf-lab/scripts/bpf/` (`bpf-alloc.sh`, `alloc_ctx.bt.in`,
`PcScopes.java`, and the report tools `AllocReport.java` and `AllocDiff.java`). Per run, under
`<run dir>/harness/target-host/`: `bpf-alloc.<runtime>-<iteration>.{txt,raw,perf.map,scopes,bt,bpftrace.log}`.

## Requirements

- A VM or bare metal with uprobes (not an unprivileged container), passwordless sudo, bpftrace ≥ 0.20, gdb.
- `libjvm.debuginfo` of the snapshot JDK (a JDK build keeps it in
  `build/<conf>/support/modules_libs/java.base/server/`) and a libjvm built with frame pointers.
- First use per libjvm build: `bpf-alloc.sh offsets` reads struct offsets with gdb (about 1.5 min), cached in
  `~/.cache/bpf-alloc/`.

## Things to know (each was hit on the real workload)

- The app runs with `-XX:-UseTLAB` so that every allocation reaches the runtime: counts are exact, throughput is
  meaningless.
- bpftrace attaches with `-p <pid>`, so Hyperfoil (same libjvm) is not slowed down. Allocations in the first
  500 ms after attaching are counted as `@settle_skipped`, not attributed.
- No uretprobes: they crashed the app under G1 (HotSpot reads `last_Java_sp[-1]`, the slot a uretprobe hijacks).
  The calling entry point is found by walking the frame-pointer chain instead.
- Map keys are small integers; with long string keys, bpftrace's map dump at exit never finished.
- Do not add `ustack` to the probe on kernel 7.3.5: a version with it coincided with three VM resets in a row.
- Per-site counts lose or garble a few percent (preemptible uprobe programs and non-atomic `count()`); entry
  point totals are exact.
- On Fedora, sudo on a tty emits OSC 3008 escape sequences that hang qDup; the harness pipes sudo'd commands
  through `cat`.
- Clean up after an interrupted run with `tools/cleanup.sh`, never `pkill -f` from a command line (it matches
  and kills the shell running it).
- Running a series unattended: `systemd-run --user -p Type=forking tmux -L e2e new-session -d ...` with the shell
  environment sourced; `nohup`/`setsid` did not survive VM resets.

## CPUs in the VM

Guest vCPU ids are QEMU hot-plug slots, not host CPUs, and without host-side pinning the vCPUs float between host
L3 caches within seconds. `config/envs/vm.env` only keeps the workloads apart; for real affinity pin on the host
(`incus config set <instance> limits.cpu=<list>`). Background: header of
`archive-2026-12-pre-reorg/run-benchmark-vm.sh`.

Validation of the probe against gdb on `alloc-exp` and the full design history:
`archive-2026-12-boxed-allocs/E2E-BPF-SESSION-CONTEXT.md` (sections 3 and 4).
