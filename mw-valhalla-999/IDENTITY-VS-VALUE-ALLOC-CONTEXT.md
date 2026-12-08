# Session context: extra allocations with value classes vs identity classes

Read this first in the new session. Goal: find which allocations seen in the end-to-end benchmark
with boxed types as **value classes** (`--with-preview --with-vc`) are **extra** compared with a run
where boxed types are **identity classes** (no preview), and explain the differences.

Background to read as needed (all on this instance unless pushed):
- `E2E-BPF-SESSION-CONTEXT.md` (same directory): how the BPF profiler was built, how to run it,
  all pitfalls, the first preview results. Sections 3, 4 and 7 are the important ones (7 = a second
  session: SA scopes for sites, LogCompilation, async-profiler `cstack=vmx` vs bpf).
- `e2e-bpf-results/LONG-SITES-AND-AP-VS-BPF.md` and `long-sites-inlining.txt`: inlining analysis of the
  `Long` sites in the value run (see section 6 for the claims to verify here).
- Skill `~/private/skills/jdk-debug/.agents/skills/hotspot-bpf-tracing/SKILL.md` (+ `references/pitfalls.md`).
- `alloc-exp/README.md` section 3: the same identity-vs-preview "baseline diff" done with JFR on a
  micro benchmark (scenarios `fresh` = moved, `cached-call` / `flat-field` = extra).

## 1. The task

1. Run the benchmark with BPF allocation profiling **without** `--with-preview --with-vc`
   (identity classes), next to a fresh run **with** them (value classes).
2. Compare allocations, focusing on boxed types (`java.lang.Integer`, `Long`, `Short`, `Byte`,
   `Character`, `Boolean`, `Float`, `Double`), and attribute differences to code.
3. Rebuild Quarkus/Hibernate without `--enable-preview` **only if needed** (see section 3: probably not).

## 2. Starting state (verify; this file was written at the end of the previous session)

- Local, unpushed commits: colata `main` (6 ahead of origin incl. this file), spring-quarkus-perf-comparison
  `topic.mw-valhalla` `03696f3`, `7492928`, `7f0e567` (bpf profiler, SA scopes, async-profiler alloc mode).
  On a new instance they must be pushed/copied first.
- isx VM `tpl-mw-valhalla-vm`: Fedora 45, kernel 7.3.5, bpftrace 0.26.0, 24 floating vCPUs.
- JDK: `~/src/jdk/build/release-linux-x86_64/images/jdk` (28-internal, jdk commit 4626910), debuginfo in
  `~/src/jdk/build/release-linux-x86_64/support/modules_libs/java.base/server/libjvm.debuginfo`.
- Hibernate: `~/src/hibernate-orm` at tag 8.0.0.CR1, local edits only to version files
  (`hibernateVersion=8.0.0.CR1-custom`, `orm.jdk.max=28`, version marker) — **no value classes in
  Hibernate source**. Installed as `~/.m2/.../hibernate-core/8.0.0.CR1-custom`.
- Quarkus: `~/src/quarkus` `main`, `pom.xml` edited to `hibernate-orm.version=8.0.0.CR1-custom`,
  installed as `999-SNAPSHOT` (built 2026-11-26 via `build-custom-hibernate-quarkus.sh`).
- Previous preview results (text): `e2e-bpf-results/quarkus3-jvm-preview-vc.txt` (bpf-1, 230,402 requests)
  and `quarkus3-jvm-preview-vc-bpf2.txt` (bpf-2, 209,329 requests, with SA scopes). Raw data is NOT in git:
  `~/e2e-runs/bpf-2/` (target-host with `.raw/.perf.map/.scopes`, `compilation-pid*.log`, `logc-i.txt`) and
  `~/tmp/bpf-alloc.quarkus3-jvm-0.raw` (bpf-1) on this instance only. Re-run the value case anyway, back to
  back with the identity run, with the same options. Run-to-run JIT/tiering variation is large (session 2:
  `BigIntJdbcType$2.doExtract` stayed C1 in bpf-2), so consider 2 runs per variant.

## 3. Do the libraries need a rebuild? (checked: probably no)

What the flags change (`run-benchmark-vm.sh`):
- `--with-preview`: app JVM gets `--enable-preview` → `java.lang.Integer` & co. are value classes at
  runtime (JDK `META-INF/preview` variants), independent of how the calling code was compiled.
- `--with-vc`: the **app** (`spring-quarkus-perf-comparison/quarkus3`) is compiled with
  `-Dmaven.compiler.enablePreview=true -Dmaven.compiler.release=28` (default: release 21). The app is
  rebuilt on every benchmark run, so dropping the flag rebuilds it as identity bytecode.
- Neither flag changes the Hibernate/Quarkus jars in `~/.m2`.

Checked at the end of the previous session:
- `hibernate-core-8.0.0.CR1-custom.jar`, `quarkus-hibernate-orm`, `quarkus-hibernate-orm-panache`:
  class file major 72, **minor 0** = JDK 28 bytecode, NOT preview (preview = minor 65535). They load
  without `--enable-preview`. (`build-no-preview.sh` style build: JDK 28, no preview flags.)
- App classes built with `--with-vc` (e.g. `org/acme/domain/Fruit.class`): minor 65535 (preview).
- `java -cp hibernate-core.jar` with/without `--enable-preview`: loads both ways; `Integer.isValue()`
  false / true.

So the identity run should work with the current `~/.m2` as is. Verify first:
```bash
cv(){ unzip -p "$1" "$2" | od -An -tu1 -N8 | awk '{print "minor="$5*256+$6, "major="$7*256+$8}'; }
cv ~/.m2/repository/org/hibernate/orm/hibernate-core/8.0.0.CR1-custom/hibernate-core-8.0.0.CR1-custom.jar org/hibernate/engine/spi/EntityKey.class
J=~/.m2/repository/io/quarkus/quarkus-hibernate-orm/999-SNAPSHOT/quarkus-hibernate-orm-999-SNAPSHOT.jar; cv $J $(unzip -l $J | awk '/\.class$/{print $4; exit}')
```
If anything shows minor=65535, or the identity run fails with `UnsupportedClassVersionError`
("preview features are not enabled"), rebuild without preview:
`cd ~/src/colata/mw-valhalla-999 && ./build-custom-hibernate-quarkus.sh` (no `--with-preview`; it runs
`build-no-preview.sh` for Quarkus; `--skip-hibernate` / `--skip-sample` / `--skip-verify` exist; needs
`JAVA_28_HOME` exported = the JDK image above, `JAVA_25_HOME=/usr/lib/jvm/java-25`). The
`--with-preview` variant compiles Hibernate/Quarkus-Hibernate modules as preview bytecode
(`build-with-preview.sh`, `enable-preview.gradle`); keep in mind that a preview-compiled library would
be a third variable (javac output for value-class-aware code), not needed for this comparison.

## 4. Runs

```bash
cd ~/src/colata/mw-valhalla-999
R=~/src/spring-quarkus-perf-comparison/scripts/perf-lab/run
rm -rf $R; ./run-benchmark-vm.sh --with-prof-bpf --with-log-compilation                          # identity
mkdir -p ~/e2e-runs/id-1 && cp -r $R/target-host ~/e2e-runs/id-1/ && mv ~/tmp/compilation-*.log ~/e2e-runs/id-1/
rm -rf $R; ./run-benchmark-vm.sh --with-preview --with-vc --with-prof-bpf --with-log-compilation  # value classes
mkdir -p ~/e2e-runs/vc-3 && cp -r $R/target-host ~/e2e-runs/vc-3/ && mv ~/tmp/compilation-*.log ~/e2e-runs/vc-3/
```
- Each run ~5 min. Outputs per run: `bpf-alloc.quarkus3-jvm-0.{txt,raw,perf.map,scopes}` (`.scopes` = SA:
  tier, nmethod address, inlined frames with bci/line per recorded pc), `hf-quarkus3-jvm-0.log`, Hyperfoil
  `hyperfoil/*/run/*/all.json`, load-test log (check for `hs_err`/exceptions). Requests per run = sum of
  `requestCount` over the phases in `all.json` (as in session 2).
- Inlining at a site: `java -jar ~/tools/logc.jar -i compilation-<pid>.log > logc-i.txt`, then
  `./inline-path.py logc-i.txt <compile id | method regex | 0x<pc> --log <log>> '<callee regex>'`
  (nmethod address in `.scopes` = `address='...'` of `<nmethod compile_id=...>` in the log).
- Clean up leftovers between interrupted runs (see E2E context section 3; never `pkill -f <pattern>`
  from a command line containing the pattern).
- Optional middle variant to separate effects: `--with-preview --with-prof-bpf` (runtime value
  classes, app bytecode release 21) — tells whether app compilation with preview matters.
- Do not keep raw/perf-map files in git (user rule: no binaries; only final text reports go into
  `e2e-bpf-results/`, e.g. `quarkus3-jvm-identity.txt`, a diff report).

## 5. How to compare (pitfalls to handle)

- **Normalize by work done.** The load is fixed-duration; traced throughput differs between runs
  (~1700 req/s in the preview run), so absolute counts are not comparable. Use allocations per request:
  total requests served while traced = Hyperfoil warmup + loadTest phases (`all.json`, or the
  `hf-*.log` summary lines). bpftrace was attached before warm-up, so all phases count.
- **Granularity.** Compare per class first (totals and per entry point: C2 / C1 / INT / ANY store_buf),
  then per (class, compilation unit) for C2 sites (`@c2_site`, resolved via the perf map) and
  store_buf callers (`@buf_site`). JIT/inlining decisions differ between runs, so compilation units
  can move; aggregate up if per-site deltas look noisy.
- **Raw format** (`alloc_ctx.bt.in` output, parse like `scripts/bpf/alloc-report.py` does):
  `ctx <id> <label>`, `@klass[<Klass*>]: <name>`, `@alloc[<ctx>, <Klass*>]: n`,
  `@c2_site[<Klass*>, <pc>]: n`, `@buf_site[<Klass*>, <pc>]: n`. Klass* values differ between runs:
  join on class name, resolve pcs with each run's own perf map.
- `compare-bpf-ap.py` (this directory) already normalizes and compares bpf vs async-profiler per request;
  it is a good starting point. Write a small `alloc-diff.py` (e.g. next to `alloc-report.py` in
  `spring-quarkus-perf-comparison/scripts/perf-lab/scripts/bpf/`) that takes two
  (raw, perf.map, requests) triples and prints per-class and per-site deltas per request, boxed
  classes first, then the biggest non-boxed deltas (value classes can also *remove* allocations of
  other classes, e.g. via scalarization/flattening).
- **What "extra" means** (alloc-exp findings): a value-class box allocated by C2 at an escape point
  (materialization) is extra only if the identity run had no allocation for it, e.g. a cached
  `Integer.valueOf` box (-128..127) or an existing reference passed through a call with scalarized
  calling convention (`cached-call`), or a flattened field read back (`flat-field`). If the identity
  run allocates the same box at its `new` (`fresh`), it merely moved. `store_value_type_fields_to_buf`
  allocations from C2 callers (scalarized return → heap object) are value-class-only by construction.
- Expect the identity run to show `Integer`/`Long` mostly at `Integer.valueOf`/`Long.valueOf` `new`
  sites inlined into callers; with value classes these become materializations in the callers.
- To get bytecode-level detail for a suspicious site (which bytecode materializes), use
  async-profiler `event=alloc,cstack=vmx` + `alloc-exp/tools/AllocAnalyzer.java --baseline` on short
  recordings (alloc-exp README sections 2-3, 5), or the `value-class-diagnostics` /
  `async-profiler-alloc-debug` skills.

## 6. Questions to answer

1. Per request, how many `Integer`/`Long`/... allocations in identity vs value runs, per entry point?
2. Which C2 compilation units / store_buf callers account for the extra boxes? Session 2 *argued*
   (from inlining, not measured) that the three OpenTelemetry `Long` sites (C2 buffers the scalarized Long
   inside inlined `HashMap.putVal` because it is stored into the erased `Object` field
   `HashMap$Node.value`) also allocate in the identity build, and that only the Micrometer lambda `Long`
   (`VertxHttpServerMetrics.responseEnd:268`, `sample::stop` via `Function<Timer, Long>`, result
   discarded) is avoidable. Verify both with the identity numbers per request. (Preview run had
   `Long` C2 sites in OpenTelemetry `InternalServerAttributesExtractor.onStart`,
   `HttpCommonAttributesExtractor.onEnd`, Quarkus `HttpInstrumenterVertxTracer$AdditionalServerAttributesExtractor.onEnd`,
   Micrometer `VertxHttpServerMetrics` lambda; store_buf from C2 callers such as
   `HttpServerAddressAndPortExtractor.extract`, `VertxUtil.extractRemoteHostPort`,
   `getHttpResponseStatusCode`, Hibernate `AbstractSharedSessionContract` lambda, `BigIntJdbcType$2.doExtract`.)
3. Why were 79% of `Integer` allocations in the preview run in **C1** code? Does identity show the
   same (then it's tiering, not value classes)? Session 2 found the store_buf "compiled" callers are C1
   code and tiering varies a lot between runs; check `.scopes` tiers in both variants.
4. Are there classes with *fewer* allocations in the value run?
5. Summarize findings in a text report under `e2e-bpf-results/` and update this file / the E2E
   context with conclusions and next steps. Local commits only; don't push unless asked.

## 7. Outcome (session 3, done; details: `e2e-bpf-results/IDENTITY-VS-VALUE-ALLOCS.md`)

- Section 3 was wrong: the `~/.m2` libraries contained preview class files (hibernate-core 2,496 classes,
  quarkus-hibernate-orm, panache), and the identity app build failed. They were rebuilt without preview
  (`build-custom-hibernate-quarkus.sh --skip-sample --skip-verify`); preview jars saved in
  `~/m2-backup-preview/m2-preview-libs.tar`. All new runs (id-1..4, vc-3..6, mid-1 in `~/e2e-runs/`) use the
  non-preview libraries.
- Extra boxes per request (value vs identity): Integer +4.6 (3.3-4.3 → 6.9-11.1), Boolean +0.8 (0 → 0.3-1.0),
  Long +0.7 (≈ noise). Main cause: **C1 (and interpreter) reads of flattened `Integer`/`Boolean` fields** (Hibernate
  `Limit`, `FetchOptions`, `Size`, `QueryOptionsImpl`; OTel `AddressAndPort.port`) allocate a box per `getfield`.
  Identity loads the reference. This happens during the warm-up phase in C1 code, before C2 code is installed (C2 arrives at
  the same time in both variants).
- C2 Long sites (OTel x3, Micrometer lambda) allocate in identity too: moved, not extra. store_buf: moved, except
  cached values (ids 1..10 in `BigIntJdbcType$2.doExtract`, `Integer.valueOf(-1)` in `getHintedLockTimeout`).
  The former "VM other" boxes are `Runtime1::buffer_value_args`.
- Fewer in the value run: C2 Integers (2.7/req in identity → 0).
- Probe: `@c1_site` and the buffer_value_args/load_flat_array entry points added. **Do not use `ustack` in the probe**:
  three VM resets in a row coincided with it. Run series detached via `systemd-run --user -p Type=forking tmux ...`
  with `~/e2e-runs/env.sh` sourced (see the report, section 5).
- Next steps: report section 6 (steady-state window, buffer_value_args callee, C1 flat-field read improvement).
