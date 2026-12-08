# Extra allocations with value classes vs identity classes (quarkus3-jvm, bpf)

Question: which allocations seen with boxed types as **value classes** (`--enable-preview`, JEP 401) are
**extra** compared with a run where they are **identity classes**, and why.

Files next to this one:
- `identity-vs-value-per-run.txt`: per-run totals per request (all 9 runs).
- `identity-vs-value-diff.txt`: `alloc-diff.py` output, identity (id-3 + id-4) vs value (vc-5 + vc-6), per entry point,
  per origin, per C2/C1/store_buf site (compilation unit, allocating frame, full inlining chain).
- `value-vs-mid-diff.txt`: value (vc-5) vs middle variant (mid-1: preview runtime, app compiled for release 21).
- `quarkus3-jvm-identity-id3.txt`, `quarkus3-jvm-preview-vc-vc6.txt`: single-run `alloc-report.py` reports (with C1 sites).

## 1. Setup

| run | flags | probe | requests |
|---|---|---|---|
| id-1, id-2 | none (identity) | C2 + store_buf sites | 207,404 / 221,851 |
| vc-3, vc-4 | `--with-preview --with-vc` | C2 + store_buf sites | 205,151 / 205,602 |
| id-3, id-4 | none | + **C1 sites** | 206,272 / 214,265 |
| vc-5 | `--with-preview --with-vc` | + C1 sites | 220,470 |
| mid-1 | `--with-preview` (app bytecode release 21) | + C1 sites | 202,243 |
| vc-6 | `--with-preview --with-vc` | + C1 sites + `Runtime1::buffer_value_args`/`load_flat_array` entry points | 204,175 |

All: `-XX:-UseTLAB`, `-XX:+LogCompilation`, whole load traced (warm-up 2 min + load 30 s), counts divided by the
requests of both phases (Hyperfoil `all.json`). Raw data: `~/e2e-runs/<run>/` (not committed).

**Library rebuild was needed** (contrary to the earlier context file): the `~/.m2` jars from the previous session
contained preview class files (minor 65535): `hibernate-core` 2,496 of 9,327 classes, `quarkus-hibernate-orm`
56 of 190, panache modules. The identity build failed to compile the app ("uses preview features of Java SE 28").
Javac had marked them as preview-dependent. The only visible difference in the checked class was the version (the
`ACC_IDENTITY` flag is the old `ACC_SUPER` bit). The preview jars are saved in `~/m2-backup-preview/m2-preview-libs.tar`.
The libraries were rebuilt with `build-custom-hibernate-quarkus.sh --skip-sample --skip-verify` (no `--with-preview`): Hibernate is now release 17 bytecode (major 61), and no
preview class files are left in the custom jars. **All runs here use the same non-preview libraries**, so identity and value
runs differ only in `--enable-preview` (and the app's compile flags). The earlier bpf-1/bpf-2 runs used the preview jars.

**Exactness:** `@alloc` counts are exact (`Fruit`, `FruitDTO` = 10.000/req in every run). The site maps
(`@c1_site` especially) lose or garble a few % (C1 site totals 0.4-5% below the C1 allocation counts; the
probe runs preemptible and `count()` is a read-modify-write), so per-site numbers are approximate (±5%).

**Noise:** run-to-run JIT variation is large. Totals vary from 1563 to 1729 allocations/req between identity runs, and C1
allocations from 82 to 136/req between value runs. Only differences larger than that spread are attributed below.

## 2. Answer in one table (per request)

From `identity-vs-value-per-run.txt`:

| | identity (4 runs) | value (4 runs) | mid-1 |
|---|---|---|---|
| all instances | 1563-1729 | 1589-1638 | 1595 |
| **java.lang.Integer** | **3.3-4.3** | **6.9-11.1** | 14.3 |
| of which C1 | 1.0-1.2 | 5.5-8.5 | 12.1 |
| **java.lang.Long** | 4.65-5.38 | 5.36-6.15 | 5.14 |
| **java.lang.Boolean** | 0 | 0.34-0.99 | 0.85 |
| Integer+Long via store_buf / buffer_value_args / VM-other | 0 | 2.5-4.4 | 3.5 |

Short, Byte, Character, Float, Double: no difference (Byte 0.002/req, Double 0.001/req in both).

Pooled identity (id-3+id-4) vs value (vc-5+vc-6) by origin (`identity-vs-value-diff.txt` section 2b):

| class / origin | id/req | vc/req | verdict |
|---|---|---|---|
| **Integer** total | 3.71 | 8.32 | **+4.6** |
| C1 site other than `Integer.valueOf` = **flattened-field `getfield` in C1 code** | 0 | 5.68 | **extra** |
| C2 `new` (identity: in inlined `Integer.valueOf`) | 2.70 | 0 | removed or moved |
| C1 `new` in `Integer.valueOf` (non-cached value) | 1.01 | 1.14 | same |
| store_buf (C1/interpreted caller of a C2 method returning a scalarized Integer) | 0 | 1.09 | mostly moved, 0.19 extra (cached `-1`) |
| `Runtime1::buffer_value_args` (C1 method entered from C2 with scalarized args) | 0 | 0.40 | probably extra (see 3.4) |
| interpreter `read_flat_field` | 0 | 0.09 | **extra** |
| **Long** total | 4.81 | 5.53 | **+0.7** (≈ noise) |
| C2 | 4.80 | 4.01 | moved (same sites, see 3.2) |
| C1 `new` in `Long.valueOf` (standalone C1 `Long.valueOf`, tier 3) | 0.005 | 0.76 | moved (identity: standalone C2 `Long.valueOf`, 1.22/req) |
| store_buf | 0 | 0.43 | moved, except `BigIntJdbcType$2.doExtract` 0.10 = **extra** (ids 1..10, cached) |
| `buffer_value_args` + VM-other | 0 | 0.33 | probably extra |
| **Boolean** total | 0 | 0.82 | **extra**: all flattened-field `getfield` in C1 code |

## 3. Why

### 3.1 Main cause: C1 reading flattened `Integer`/`Boolean` fields

Net extra boxes (pooled): Integer +4.6, Boolean +0.8, Long +0.7 = +6.1/req. Flat-field reads in C1 alone are
+6.5/req (Integer 5.68 + Boolean 0.81). That is more than the net because the value run also *removes* ~1.7 Integers/req (3.5).

With `--enable-preview`, fields of type `Integer`/`Boolean`/`Long` in ordinary classes are flattened
(nullable flat fields), also in classes compiled without preview (Hibernate here is release 17 bytecode; mid-1 shows
the same with the app compiled for release 21). A `getfield` of such a field must produce a reference. C2 keeps the value
scalarized when it does not escape. **C1 always allocates a new heap box** (via the `new_instance` stub,
`Runtime1::new_instance`), and the interpreter does too (`read_flat_field`). In the identity run the same `getfield` just loads the existing
reference: no allocation. This is alloc-exp's `flat-field` scenario.

Top sites (C1, allocating frame = a `getfield` at bci 1 of a getter, inlined into a C1 compiled caller; verified with javap):

| field | getter | callers (C1) | vc/req |
|---|---|---|---|
| `Limit.maxRows`, `Limit.firstRow` (`Integer`) | `Limit.getMaxRows@1`, `getFirstRow@1`, `isEmpty@1/@8` | `JdbcOperationQuerySelect.isCompatibleWith`, `ConcreteSqmSelectQueryPlan.performList`, `JdbcSelectSqlFinalizer.finalizeSql`, `QueryOptions.hasLimit`, `DeferredResultSetAccess.getResultCountEstimate`, ... | ~2.5 |
| `FetchOptions.batchSize` (`Integer`, record) | `FetchOptions.batchSize@1` | `LoadQueryInfluencers.effectivelyBatchLoadable`, `AbstractBatchEntitySelectFetchInitializer...isBatchDisabled`, `Loadable.isAffectedByBatchSize` | ~1.1 |
| `Size.precision`, `Size.scale` (`Integer`) | `Size.getPrecision@1`, `getScale@1` | `DdlTypeImpl.getTypeName` | 0.4 |
| `QueryOptionsImpl.readOnlyEnabled`, `resultCachingEnabled`, `queryPlanCachingEnabled` (`Boolean`) | `isReadOnly@1`, `isResultCachingEnabled@1`, `getQueryPlanCachingEnabled@1` | `SessionImpl.internalLoad`, `SelectionQueryImpl.isQueryPlanCacheable` | ~0.8 |
| OTel `AddressAndPort.port` (`Integer`) | `InternalServerAttributesExtractor.onStart@33` (`port != null && port > 0`, then `(long) port`: only unboxed) | | 0.17 |
| OTel jdbc `DbInfo` port (AutoValue) | `JdbcAttributesGetter.getServerPort` | | 0.11 |
| Micrometer `DistributionStatisticConfig` fields | `access$700@1` from `Builder.validate` | | 0.21 |

(vc-5 numbers; the full list is in `identity-vs-value-diff.txt` sections 4-5.)

**Tiering:** it is not that methods stay in C1 longer with value classes. The C1 callers above get their
C2 code at the same time in both variants (e.g. `JdbcOperationQuerySelect.isCompatibleWith` at 62.5 s vs 63.9 s,
`ConcreteSqmSelectQueryPlan.performList` 62.4 s vs 65.6 s). The boxes come from the period both variants spend
in C1 code, mostly the warm-up phase, and only the value run allocates there. So the size of this extra scales with
how much code runs in C1 in a run (C1 allocations 82-136/req between runs). Two value-class effects add to it:
- C2 compiles are ~25% slower with value classes (C2 time 177-182 s vs 144-152 s; 3,254-3,278 vs 3,393-3,441 level-4
  compiles in the same window, more level-3 code: 5,119-5,230 vs 4,734-4,831). No C2 compile failures in either.
- Trivial getters of flattened fields are no longer "trivial": `Limit.getMaxRows`, `QueryOptionsImpl.isReadOnly` are
  compiled at level 1 (final) in identity, and at level 2 then 4 in the value run.

Session 2's question "why are 79% of Integer allocations in C1" is answered by this. Identity has 1.0-1.2 C1 Integers/req
(non-cached `Integer.valueOf` in pgjdbc `TypeInfoCache`, JBoss logging, epoll); the value run adds the flat-field boxes.

### 3.2 The C2 `Long` sites moved; they are not extra (verifies session 2)

Identity allocates the same Longs at `Long.valueOf@31:998` (the `new`) inlined into the same compilation units. The value run
allocates them at the materialization point in the inlined `HashMap.putVal` (bci 29/19, stored into `HashMap$Node.value`):

| site | identity C2 /req | value C2 /req |
|---|---|---|
| `InternalServerAttributesExtractor.onStart:33` (port; unit `SqlClientAttributesExtractor.onStart` or itself) | 1.73 | 1.55 |
| `HttpCommonAttributesExtractor.onEnd:96` (status code, unit `HttpServerAttributesExtractor.onEnd`) | 0.76 | 0.78 |
| `AdditionalServerAttributesExtractor.onEnd:336` (body size) | 0.75 | 0.78 |

So session 2's claim holds: the three OpenTelemetry sites allocate in the identity build too (values > 127).

The **Micrometer lambda Long** (`VertxHttpServerMetrics.responseEnd:268`, `sample::stop` through
`Function<Timer, Long>`) **also allocates in the identity build**. Identity: 0.73/req in `apply` (id-1), or
0.23/req in `NoopOpenTelemetryExemplarContextUnwrapper.executeInContext` plus a share of the standalone C2
`Long.valueOf` (id-3/id-4). Value: 0.69/req (vc-3), 0.48 + 0.15 (vc-5/6). Which unit allocates depends on inlining in each run, but in
both variants the Long exists whenever `apply` is not inlined into a caller that drops the result. It is
avoidable in both (C2 inlining or not using a value-returning method reference), so it is **not a value-class extra**.

### 3.3 store_buf: mostly moved, extra only where identity hits the box cache

`store_value_type_fields_to_buf` runs when a C1 or interpreted caller calls C2 code that returns a value object
scalarized. In identity, the C2 callee itself allocates the box (identity has standalone C2 `Integer.valueOf` 0.72/req and
`Long.valueOf` 1.22/req compilation units, which disappear in the value run). The box exists in both unless
the value is in the cache (-128..127), where identity returns the cached reference:
- **Extra** (cached in identity): `BigIntJdbcType$2.doExtract@11:72` → `Long.valueOf(rs.getLong())`, the entity ids
  are 1..10 (0.10-0.31/req, depends on whether `doExtract` stayed C1; bpf-2 had 2.8/req). `AbstractSharedSessionContract.lambda$getHintedLockTimeout$0@1:1182`
  `Integer.valueOf(WAIT_FOREVER_MILLI)` = `Integer.valueOf(-1)` (0.13-0.42/req).
- **Moved** (values > 127): status code 200 (`getHttpResponseStatusCode`, `HttpCommonAttributesExtractor.onEnd@17`),
  peer ports (`getNetworkPeerPort`, `VertxUtil.extractRemoteHostPort`), content length, Micrometer durations.
- Not determined: "Interpreter" store_buf Integer (0.35-0.49/req): no Java caller is recorded for interpreted callers.

The JDK keeps the box caches as **non-flat** reference arrays (`ValueClass.newReferenceArray` in
`Integer/Long/...Cache.newCacheArray`), so cache hits themselves do not allocate.

### 3.4 `Runtime1::buffer_value_args` (vc-6: Integer 0.40, Long 0.20/req) = earlier "VM other runtime path"

A C1-compiled method called from C2 through the scalarized calling convention has to buffer its value-object arguments on entry.
In earlier runs this was the unattributed "VM other" path (vc-6 with the new entry points: Integer VM-other went from 0.5-0.9/req
to 51 objects in total). It is extra whenever the C2 caller had an existing reference (cached box or field value) and moved when
the caller had just created the value. The callee is not recorded yet (next step: record the `Method*` argument).

### 3.5 Fewer allocations in the value run

- **Integer in C2: 2.70/req → 0.** Identity C2 Integers in `TypeInfoCache.getPGArrayElement` (`Integer.valueOf(oid)` as
  a map key), `PgConnection/OpenTelemetryConnection.createArrayOf`, `ClientAddressAndPortExtractor.extract`,
  `getHttpResponseStatusCode`. In the value run there are no C2 Integer allocations at all: presumably C2 keeps these scalarized (map lookups
  only use `equals`/`hashCode` of the value; not verified per site) or hands them to C1/interpreter callers (store_buf). About 1.7/req of identity's Integers have no counterpart in the value run.
- Non-boxed classes: per-class deltas go both ways (`HashMap$Node`, `EntityKey`, `EntityHolderImpl`, `StoreDTO`, ...)
  and are of the same size as identity-vs-identity differences (id-3 vs id-4: total -158/req). No systematic change
  outside the box classes. `EntityKey` etc. are identity classes in this build (no value classes in Hibernate source).

## 4. Middle variant (mid-1: `--with-preview`, app compiled for release 21)

Same categories and sites as the value runs (`value-vs-mid-diff.txt`). It had the most C1 code of all runs (136 C1/req), hence the most
flat-field boxes (Integer 14.3/req). Compiling the app with preview does not matter here. The runtime flag decides
(flattening of `Integer`/`Boolean`/`Long` fields happens in non-preview class files too).

## 5. Tooling changes (spring-quarkus-perf-comparison, local)

- `scripts/bpf/alloc-diff.py` (new): compares two variants (each one or more runs, pooled) per request. Covers entry points,
  boxes by origin, sites per compilation unit / allocating frame / full chain, classes with the largest delta, C2 sites of all classes.
- Probe: `@c1_site` (return pc into the C1 nmethod, via the frame-pointer chain: the C1 `new_instance` stub starts
  with `enter()`), resolved by the SA scopes step too. New entry points `Runtime1::buffer_value_args{,_no_receiver}`,
  `Runtime1::load_flat_array`. `alloc-report.py` prints C1 sites.
- **Crash warning:** a version of the probe with `ustack(perf, 8)` for "VM other" allocations coincided with three VM
  resets in a row (abrupt, no panic in the journal; the journal loses the last seconds). The `ustack` was removed. With
  only `@c1_site` and the extra entry points, 5 runs (id-3, vc-5, mid-1, id-4, vc-6) completed without problems. The cause is not proven, but avoid
  `ustack` in this probe on this kernel (7.3.5).
- Running the series detached: `nohup`/`setsid` did not survive the resets, of course. For future runs:
  `systemd-run --user -p Type=forking tmux -L e2e new-session -d ...` with the shell environment sourced
  (`~/e2e-runs/env.sh`). Without the environment qDup exits immediately.

## 6. Next steps

1. Steady state: attach bpf only for the 30 s load phase (or snapshot the maps at the end of warm-up) to measure the
   extra boxes once most code is C2. The C1 flat-field extra should mostly disappear then, and the C2/store_buf picture remains.
2. Record the callee (`Method*`, arg 1) at `Runtime1::buffer_value_args` and the Java caller of interpreted store_buf
   calls, to classify those 0.6 + 0.4 boxes/req.
3. C1 could avoid the box for a flat-field read whose result is only null-checked/unboxed (e.g. OTel
   `port != null && port > 0` then `(long) port`): a possible C1 improvement to discuss with the Valhalla team, together with
   the "trivial method" classification of flat-field getters (level 1 in identity, 2→4 with value classes).
4. Per-site counts lose a few %: make the site maps exact (e.g. per-CPU arrays indexed by a hash, or `@x = sum(1)`
   with preemption disabled) if exact per-site numbers matter.
