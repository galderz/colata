# Long allocation sites, inlining, and async-profiler (cstack=vmx) vs bpf

quarkus3-jvm, `--enable-preview`, app built with release 28 + preview (value classes), whole load
(2 min warm-up + 30 s load) profiled, `-XX:-UseTLAB`. Runs (raw data in `~/e2e-runs/`, not committed):

| run | profiler | requests | notes |
|---|---|---|---|
| bpf-1 | bpf | 230,402 | earlier session, `quarkus3-jvm-preview-vc.txt` |
| bpf-2 | bpf + SA scopes + `-XX:+LogCompilation` | 209,329 | `quarkus3-jvm-preview-vc-bpf2.txt` |
| ap-1 | async-profiler `-e alloc --alloc 1 --cstack vmx` + LogCompilation | 40,359 | 14 JFR chunks |
| ap-2 | same + `--chunksize 100g` | 43,104 | `quarkus3-jvm-preview-vc-ap2.txt`, `compare-bpf2-ap2.txt` |

Inlining excerpts for every site: `long-sites-inlining.txt`.

## 1. How to get the inlining at an allocation site

Best combination found:
1. **The allocation pc's debug info** gives the exact inlined frames, bci and line of the allocation:
   - async-profiler `cstack=vmx` records them per allocation (frames of type `Inlined`), or
   - for bpf: `bpf-alloc.sh scopes` (new) attaches the Serviceability Agent to the still running JVM after
     tracing and decodes the `PcDesc`/`ScopeDesc` at every recorded return pc (`PcScopes.java`, ~1 s,
     1,446 pcs). It also gives the tier (C1/C2 + level) and the nmethod address.
2. **`-XX:+LogCompilation`** + the JDK's LogCompilation tool (`jdk/src/utils/LogCompilation`,
   `mvn package` → `logc.jar`, `java -jar logc.jar -i log`) gives every compile's inlining tree *with the
   reasons* for failed inlining. The nmethod address from SA matches `address='...'` in the log, which
   identifies the exact compile id of the code that allocated. `inline-path.py` (new) prints only the
   branch of a compile's tree that leads to given callees.

`-XX:+PrintInlining` would also give reasons, but prints to stdout without compile addresses; LogCompilation
costs little (106 MB log for the run) and can run together with either profiler (`--with-log-compilation`).

## 2. The java.lang.Long C2 sites (> 200,000 in bpf-1)

All four sites are the same in all runs; only the compilation unit (which method the code was compiled
as) varies between runs.

| site (allocating frame) | bpf-2 C2 | ap-2 C2 (recorded) | why the Long exists |
|---|---|---|---|
| `InternalServerAttributesExtractor.onStart:33` `attributes.put(SERVER_PORT, (long) port)` | 388,529 (1.86/req) | 62,615 | stored into a `HashMap$Node` |
| `HttpCommonAttributesExtractor.onEnd:96` `put(HTTP_RESPONSE_STATUS_CODE, (long) statusCode)` | 134,077 (0.64/req) | 26,430 | stored into a `HashMap$Node` |
| `AdditionalServerAttributesExtractor.onEnd:336` `put(HTTP_RESPONSE_BODY_SIZE, getContentLength(...))` | 172,613 (0.82/req) | 26,353 | stored into a `HashMap$Node` |
| `VertxHttpServerMetrics$$Lambda.apply@14` (`sample::stop`, `VertxHttpServerMetrics.responseEnd:268`) | 169,485 (0.81/req) | 25,655 | returned as `Object`, then dropped |

**`attributes.put(...)` is inlined** in every C2 compile of these sites: `AttributesBuilder.put` (interface,
monomorphic profile → `UnsafeAttributes`) → `UnsafeAttributes.put:69` → `HashMap.put:644` →
`HashMap.putVal` (and `newNode`/`HashMap$Node.<init>`); only `HashMap.resize` is not inlined ("already
compiled into a medium method"). `Long.valueOf` (and `Long.parseLong` in `getContentLength`) is inlined too.
The Long is therefore not boxed at the `put` call: C2 keeps it scalarized and buffers it inside the inlined
`putVal`, at bci 29 (line 662, right after the `resize()` branch merges) or bci 19 (line 661, the
`resize()` call itself, for the first `put` into the fresh `UnsafeAttributes` of `onEnd`). The value then goes
into `HashMap$Node.value`, an erased `Object` field of a node that escapes with the map, so a heap object is
required whatever the inlining. The identity build allocates the same objects (`Long.valueOf` of a port,
status code or size ≥ 128 is not cached). Compilation units: bpf-2 compiled the first site as part of
`SqlClientAttributesExtractor.onStart` (DB spans: the port is the PostgreSQL port), ap-1/ap-2 as
`InternalServerAttributesExtractor.onStart` itself. Same allocating frame and same reason in both.

**The lambda.** `VertxHttpServerMetrics.responseEnd:268` calls
`openTelemetryContextUnwrapper.executeInContext(sample::stop, timer, ctx)`; the bound method reference
`Function<Timer, Long>` boxes the `long` returned by `Timer.Sample.stop`, and the caller discards the result.
`apply@14` is the `areturn`: the Long is buffered because it is returned through an `Object` return type
(no scalarized return). It is dead in the caller, so it would disappear if the whole chain were inlined, but
it never is:
- bpf-2: `executeInContext` is inlined into `responseEnd` (compile 11352 / 11349), but `apply` is not:
  "already compiled into a big method" (its own C2 code, compile 11370, inlined `Sample.stop` → 14.8 KB).
  The allocation is in `apply` (compiles 11370 and 13268).
- ap-1/ap-2: `executeInContext` is not inlined into `responseComplete`/`responseEnd`
  ("NodeCountInliningCutoff" in ap-1); `apply` is inlined into `executeInContext` (compiles 13163 / 12418),
  and the Long is buffered at `executeInContext`'s return.

## 3. Line numbers and call stacks

- async-profiler (`cstack=vmx`) gives the full stack with tier per frame, bci and line, e.g. for the lambda:
  `Http1ServerConnection.responseComplete:288 < reportResponseComplete:334(i) < VertxHttpServerMetrics.responseEnd:43(i) < responseEnd:268@175(i) < NoopOpenTelemetryExemplarContextUnwrapper.executeInContext:14@2 [C2] > VertxHttpServerMetrics$$Lambda.apply@14`.
  Hidden-class frames (the lambda's `apply`) have no line numbers; the enclosing frame has.
- bpf now prints, per C2 site and per `store_value_type_fields_to_buf` caller, the inlined frames from the
  compilation unit down to the allocating frame, with bci and line (section "sites with inlined frames" in
  `quarkus3-jvm-preview-vc-bpf2.txt`). It does not have the callers of the compilation unit (that would need
  a Java stack walk in BPF, e.g. `-XX:+PreserveFramePointer` + `ustack`).
- New finding from the scopes: the `store_value_type_fields_to_buf` callers that the perf map showed as
  compiled methods are **C1** code (level 2/3), e.g. `BigIntJdbcType$2.doExtract@11:72` (587,447 Longs in
  bpf-2), `VertxUtil.extractRemoteHostPort@58:86`, `Long.valueOf` calls in C1 code: a C1 caller of a
  C2-compiled method that returns a value object scalarized has to buffer the returned fields.

## 4. async-profiler (`cstack=vmx`) vs bpf

**Harness changes** (spring-quarkus-perf-comparison, existing `jfr` profiler): `--profiler-events alloc`,
`--profiler-args "--alloc 1 --cstack vmx --chunksize 100g"`, `--profiler-window load` (attach before the
load, stop after it, same window as bpf), `--async-profiler-home` (local build), `-XX:-UseTLAB` via
`--jvm-args`. `run-benchmark-vm.sh --with-prof-ap-alloc` sets all of it. Pitfalls found:
- async-profiler **4.6 crashes JDK 28 on attach** (`VM::loadAllMethodIDs`); the local build (with #1826
  "Compatibility with JDK 28") works. Only ≥ 4.6 requests `can_support_value_objects`; without it, a JEP 401
  JDK does not post `SampledObjectAlloc` for value objects at all (`JvmtiExport::post_sampled_object_alloc`).
- **`jfrconv -o collapsed` mislabels tiers**: it builds a flame graph tree and merges the interpreted/C1/C2
  variants of a frame at the same position by majority vote (`one.convert.Frame.getType`). In ap-1 this put
  78% of the `Runtime1::new_instance` allocations under frames labelled C2. `JfrAllocCollapsed.java` (new)
  writes every (stack, class) with its recorded frame types, bci and line.
- **async-profiler drops events**: `asprof metrics` before stopping showed `samples_skipped_total`
  24,224,336 of 104,895,325 (23%) in ap-2. `Profiler::recordSample` gives up when three of its 16 locks are
  busy (many threads on 4 vCPUs; a preempted holder blocks its locks), and JFR chunk switches drop events too
  (0.4% on a single thread with 3 chunk switches; `--chunksize 100g` avoids them). The drop is roughly
  uniform: objects allocated exactly N times per request come out at 0.76-0.77 N (e.g. `Fruit` 7.56/req,
  bpf: 10.000/req), the same as the overall captured fraction 0.769.

**Overhead:** in the same 150 s, the app served 209-230k requests under bpf and 40-43k under
async-profiler (≈ 5x slower). So the async-profiler run sees a less warmed-up JIT: more interpreter/C1
(`INT _new` 13.6 vs 9.4/req, `VM other` 11.2 vs 1.9/req, mostly interpreted/C1 `Unsafe.allocateInstance`
from lambda forms) and different compile shapes.

**Do the hotspots match?** Yes, after dividing by the captured fraction (`compare-bpf2-ap2.txt`):
- Per request, deterministic objects agree within ~2%: `Tuple` 43.99 vs 43.22, `StoreFruitPrice` 33.99 vs
  33.87, `BigInteger` 33.95 vs 33.81, `CollectionKey` 64.85 vs 64.73, `Fruit` 10.00 vs 9.83.
- The same four Long C2 sites come first in both, with the same allocating frames (bci/line) and same
  reasons; Integer/Boolean allocations are mostly C1 in both.
- Differences are JIT state, not the profilers: objects that C2 scalar-replaces in the better-warmed bpf run
  (`StoreDTO` 26.8 vs 34.0/req, `BigDecimal`, `String`, `EntityKey`, `VertxMDC$2` 0.8 vs 25.7/req), and run-
  specific tiering (bpf-2: `BigIntJdbcType$2.doExtract` stayed C1 → 2.8 extra Longs/req via store_buf;
  bpf-1 had 0.02/req there). Two bpf runs differ as much as bpf vs async-profiler on such items.

**Less information in async-profiler:** counts are a ~77% sample, not exact; the 5x slowdown changes what
the JIT does, so it profiles a different (less optimized) program state; ~0.6 GB collapsed / 1.7 GB JFR.

**More information in async-profiler:** full Java stacks (callers, not just the compilation unit), tier
per frame, bci + line everywhere (incl. C1 and interpreter sites, which bpf does not resolve), array
allocations (bpf only counts instances), the complete HotSpot native path (e.g. `Unsafe_AllocateInstance`,
`JVM_Clone`, `Runtime1::buffer_value_args`, which bpf lumps into "VM other").

## 5. `-XX:-UseTLAB` + `--alloc 1`: equivalent to bpf?

Not quite, but close on the *event set*; the difference is in what gets recorded:
- **Same events:** with `-XX:-UseTLAB` every allocation (interpreter, C1, C2 slow path; C2 macro expansion
  forces the slow path) goes through `MemAllocator::allocate` → `notify_allocation_jvmti_sampler`. With a
  1-byte interval, `ThreadHeapSampler::pick_next_geometric_sample` gives a threshold of 1..19 bytes, so every
  object ≥ 19 bytes is posted, and a 16-byte `Long` is skipped with probability ~3e-7 (its bytes still count
  toward the next sample). Verified on `ValueAllocs`: 19,992,913 Integers recorded vs 19,993,172 allocated
  (the difference is the JDK's own startup allocations before the agent).
- **JVMTI filters a few:** compiler threads and non-Java threads are never sampled, nor threads with
  `should_hide_jvmti_events()` (virtual-thread transitions, upcalls); value objects only with
  `can_support_value_objects`. bpf sees every `InstanceKlass::allocate_instance` of the process.
- **Arrays:** included by JVMTI (21.8M in ap-1), not by the bpf probe.
- **async-profiler then drops ~23%** (lock contention, chunk switches), reported only as a counter.
- **bpf did not sample:** every `allocate_instance` call hits the uprobe; the only gaps are the first 500 ms
  after attaching (`@settle_skipped`, single digits) and a handful of garbled names/pcs. bpf-2 counted
  `Fruit` 10.000/req and `FruitDTO` 10.000/req exactly.
