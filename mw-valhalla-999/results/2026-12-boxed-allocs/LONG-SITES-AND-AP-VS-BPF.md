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

### async-profiler (`-e alloc --alloc 1 --cstack vmx`, `-XX:-UseTLAB`)

```mermaid
flowchart TD
    A["C2 code: allocation needs a heap object<br/>(TLAB off: slow path)"] -->|"call new_instance_blob"| B["OptoRuntime::new_instance_C<br/>→ InstanceKlass::allocate_instance<br/>→ MemAllocator::allocate"]
    B --> C["notify_allocation_jvmti_sampler<br/>(interval 1 byte: every object)"]
    C -->|"JVMTI SampledObjectAlloc<br/>(value objects: can_support_value_objects)"| D["async-profiler ObjectSampler::recordAllocation<br/>→ Profiler::recordSample"]
    D -->|"not recorded: samples_skipped_total++<br/>(~23%, cause under investigation)"| X(("lost"))
    D --> E["StackWalker::walkVM (mixed):<br/>C++ frames, stub frame, then return pc into the nmethod"]
    E --> F["nmethod at pc: level() → C1 / C2 label<br/>findScopeOffset(pc) + ScopeDesc::decode<br/>→ inlined frames, method + bci per frame"]
    F --> G["call trace storage + JFR event<br/>(frame type, bci per frame; line from the method's line table)"]
    G -->|"JfrAllocCollapsed.java"| H["collapsed stacks: Class.method:line@bci_[j|1|0|i]"]
    H -->|"ap-alloc-report.py"| I["site = compilation unit [tier] > inlined frames > allocating frame<br/>(e.g. onStart [C2] > UnsafeAttributes.put > HashMap.put > putVal@29)"]
    I -->|"method name + tier of the compilation unit<br/>(no compile id, no pc in the profile)"| J["LogCompilation log → logc.jar -i → logc-i.txt"]
    J -->|"inline-path.py logc-i.txt METHOD_REGEX CALLEE_REGEX<br/>all compiles of that method; pick the level-4 one(s)"| K["inlining tree + reasons around the site<br/>(several C2 compiles of the method: ambiguous)"]
```

### bpf (uprobe on `InstanceKlass::allocate_instance`, `-XX:-UseTLAB`)

```mermaid
flowchart TD
    A["C2 code: allocation needs a heap object<br/>(TLAB off: slow path)"] -->|"call new_instance_blob"| B["OptoRuntime::new_instance_C<br/>→ InstanceKlass::allocate_instance"]
    B -->|"uprobe (every call)"| C["alloc_ctx.bt: walk the frame-pointer chain,<br/>match return addresses → entry point = new_instance_C"]
    C --> D["return pc into the C2 code = *(last_Java_sp + 8)<br/>@c2_site[Klass*, pc]++ (in-kernel map)"]
    D -->|"bpf-alloc.sh stop: maps → .raw"| E[".raw: (class, return pc, count)"]
    E -->|"bpf-alloc.sh perfmap (jcmd Compiler.perfmap)"| F["pc → compiled method name (compilation unit)"]
    E -->|"bpf-alloc.sh scopes: SA attaches to the live JVM (PcScopes.java)"| G["CodeCache.findBlob(pc) → nmethod (start address, level)<br/>PcDesc at pc → ScopeDesc chain<br/>→ inlined frames, bci, line"]
    F --> H["alloc-report.py: site = tier + nmethod + compilation unit > inlined frames > allocating frame"]
    G --> H
    E -->|"return pc"| J["inline-path.py logc-i.txt 0xPC CALLEE_REGEX --log LOG"]
    L["LogCompilation log: nmethod elements: compile_id, address, size<br/>→ logc.jar -i → logc-i.txt"] --> J
    J -->|"nmethod range containing the pc → compile id(s)"| K["inlining tree + reasons of exactly that compile<br/>(+ make_not_entrant if the code was invalidated later)"]
```

**Choosing the compilation.** A method is usually compiled several times (tier 2/3 by C1, tier 4 by C2,
recompiled by C2 after deoptimization). With bpf the recorded return pc identifies the nmethod, and
`inline-path.py <logc-i.txt> 0x<pc> <callee regex> --log <LogCompilation log>` finds the compile whose nmethod
range contains it; code-cache reuse can make that ambiguous (36 of the 1,446 pcs of bpf-2 lie in ranges that
two nmethods occupied during the run; none of the Long sites does). With async-profiler only the method and
tier are known, so the selector is a method regex and all its level-4 compiles are candidates. Example from
bpf-2: the lambda's `apply` was compiled four times (tier 2, C2 11370, tier 3, C2 13268); 11370 hit an
uncommon trap and was made not entrant, and both C2 versions allocated during the run (two different pcs,
130,586 and 38,899 Longs). In ap-1, `executeInContext` had two C2 compiles (13163, made not entrant, and
13838) and the profile cannot tell them apart. See `long-sites-inlining.txt` (every block shows the command;
`long-sites-inlining.sh` regenerates it).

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

### The two C2 compilations of the lambda's `apply` (bpf-2)

Details, full inlining trees and the script that produces them: `apply-compilations.{txt,sh}`. bpf counts
are per pc, and each pc lies in exactly one nmethod, so every allocation is assigned to its compilation:

| compile | tier | live (JVM uptime) | `Timer$Sample::stop` | code | Longs recorded | where |
|---|---|---|---|---|---|---|
| 10216 | C1 level 2 | 25.5 s – 46.9 s | not inlined ("callee uses too much stack") | 376 B | 25,479 | buffered on return from the C2-compiled `Long.valueOf` (`apply@11`, store_buf) |
| 11370 | **C2** | 46.9 s – 133.8 s | **inlined**, with the whole timer chain (CompositeTimer, OTel histogram, TimeWindowMax, ...) | 14,824 B | **130,586** | `apply@14` (areturn), new_instance_C |
| 13254 | C1 level 3 | 133.8 s – 137.6 s | not inlined | 536 B | 5,887 | `apply@11`, store_buf |
| 13268 | **C2** | 137.6 s – end | **not inlined**: "already compiled into a big method" | 424 B | **38,899** | `apply@14` (areturn), new_instance_C |

Total from this lambda in compiled code: 200,851 Longs, 0.96 per request.

- **Inlining difference:** only `Timer$Sample::stop`. `Long.valueOf` → `Long.<init>` is inlined in both, and
  the allocation is the same in both: the Long is buffered at `apply`'s `areturn` (bci 14), because it is
  returned as `Object`. So inlining the timer chain did not change the Long allocation.
- **Why it differs:** when 11370 was compiled (queued at 27.5 s), `Sample::stop` only had C1 code (10325,
  368 B). When 13268 was compiled, `Sample::stop` had its own C2 code (11393, installed at 49.8 s, 13,760 B),
  and C2 does not inline a callee whose compiled code is larger than `InlineSmallCode` (2500 on x86_64;
  `bytecodeInfo.cpp`, "already compiled into a big method").
- **Why there were two C2 compilations:** 11370 hit an `unstable_if` uncommon trap at 133.8 s, in the inlined
  `TimeWindowMax.rotate` @23 (a branch never taken before, reached through `Sample.stop` → `CompositeTimer.record` →
  `AbstractTimer.record` → `OpenTelemetryTimer.recordNonNegative` → `TimeWindowMax.record`). It was made not
  entrant (action `reinterpret`), the method went back to C1 tier 3 (13254) and was recompiled by C2 as 13268.
- No allocation other than the Long was recorded in 11370 (the inlined timer chain allocates nothing in C2
  code here), and none in `Sample::stop`'s own C2 code 11393 that 13268 calls. bpf also attributed 1 object
  with an unrelated class name to each C2 pc: the known rare garbled-name issue, not real allocations.
- The counts follow how long each version was live: 11370 for 87 s, 13268 only for the last part of the
  run (from 137.6 s; the load ended a bit under 30 s later at ~1,400 requests/s, consistent with 38,899).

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
  writes every (stack, class) with its recorded frame types, bci and line. Whether jfrconv should change:
  `../AP-JFRCONV-TIER-LABELS-CONTEXT.md`.
- **async-profiler drops events**: `asprof metrics` before stopping showed `samples_skipped_total`
  24,224,336 of 104,895,325 (23%) in ap-2. **The cause is not established.** In the source,
  `samples_skipped_total` is only incremented in `Profiler::recordSample` when `RateLimit::allow` (off by
  default) or `tryLock` on 3 of 16 locks fails; stack-walk failures are recorded as events with error frames
  instead (only 13 `break_compiled` stacks, 17,016 events, in ap-2). That points at lock contention, but it was
  not measured. Separately, JFR chunk switches lost events too (0.4% on a single thread with 3 chunk switches;
  `--chunksize 100g` avoids them), and whether those show up in the counter is not known. Investigation:
  `../AP-DROPPED-EVENTS-AND-CSTACK-CONTEXT.md`. The drop is roughly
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
- **async-profiler then drops ~23%** (cause not established, see above), reported only as a counter.
- **bpf did not sample:** every `allocate_instance` call hits the uprobe; the only gaps are the first 500 ms
  after attaching (`@settle_skipped`, single digits) and a handful of garbled names/pcs. bpf-2 counted
  `Fruit` 10.000/req and `FruitDTO` 10.000/req exactly.
