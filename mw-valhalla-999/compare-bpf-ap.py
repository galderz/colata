#!/usr/bin/env python3
"""Compare a bpf allocation profile with an async-profiler one (instance allocations, per request).

usage: compare-bpf-ap.py <bpf .raw> <bpf requests> <ap exact.collapsed> <ap requests> [--top N] [--class REGEX]
                         [--ap-captured F]

<bpf .raw>: bpf-alloc.sh output (scripts/perf-lab/scripts/bpf). <ap exact.collapsed>: JfrAllocCollapsed.java
output (scripts/perf-lab/scripts/async-profiler). The request counts (Hyperfoil all.json, warm-up + load
phases) normalize the two runs, which differ in throughput (both profilers slow the app down, differently).
Entry points are classified as in ap-alloc-report.py, so both sides use the same labels.
--ap-captured F: fraction of the allocation events async-profiler recorded, 1 - samples_skipped_total /
samples_total from `asprof metrics` (async-profiler drops events when its per-thread-hash locks are busy);
the async-profiler counts are divided by F.
"""
import collections, importlib.util, os, re, sys

args = sys.argv[1:]
def opt(name, default, conv=int):
    if name in args:
        i = args.index(name); v = args[i + 1]; del args[i:i + 2]; return conv(v)
    return default
top = opt("--top", 25); cre = opt("--class", None, re.compile); captured = opt("--ap-captured", 1.0, float)
raw, breq, col, areq = args[0], int(args[1]), args[2], int(args[3]) * captured

# --- bpf -------------------------------------------------------------------------------------------------
labels, klass, bpf = {}, {}, collections.Counter()
rows = []
for line in open(raw):
    m = re.match(r'ctx (\d+) (.*)$', line.rstrip('\n'))
    if m: labels[int(m.group(1))] = m.group(2); continue
    m = re.match(r'@klass\[(\d+)\]: (.*)$', line.rstrip('\n'))
    if m: klass[int(m.group(1))] = m.group(2).replace('/', '.'); continue
    m = re.match(r'@alloc\[(\d+), (\d+)\]: (\d+)$', line.rstrip('\n'))
    if m: rows.append((int(m.group(1)), int(m.group(2)), int(m.group(3))))
for c, k, n in rows:
    e = labels.get(c, "VM  other runtime path")
    if e.startswith("VM"): e = "VM  other runtime path"
    bpf[(e, klass.get(k, hex(k)))] += n

# --- async-profiler (same classification as ap-alloc-report.py) ------------------------------------------
here = os.path.expanduser("~/src/spring-quarkus-perf-comparison/scripts/perf-lab/scripts/async-profiler/ap-alloc-report.py")
src = open(here).read()
KNOWN = eval(re.search(r'KNOWN = (\{.*?\n\})', src, re.S).group(1))
JAVA = re.compile(r'_\[[01ji]\]$')
ap = collections.Counter()
for line in open(col):
    st, _, n = line.rstrip('\n').rpartition(' ')
    fr = st.split(';'); k = re.sub(r'_\[[ik]\]$', '', fr[-1]); fr = fr[:-1]
    if k.endswith('[]'): continue
    lj = max((i for i, f in enumerate(fr) if JAVA.search(f)), default=-1)
    e = "VM  other runtime path"
    if lj >= 0:
        for f in reversed(fr[lj + 1:]):
            if f in KNOWN: e = KNOWN[f]; break
    ap[(e, k)] += int(n)

def tot(c, pred=lambda e, k: True): return sum(n for (e, k), n in c.items() if pred(e, k))
print("per request: bpf %d requests, async-profiler %d requests%s" % (breq, round(areq / captured),
      ", async-profiler counts / %.3f (captured fraction)" % captured if captured != 1.0 else ""))
print("  %-52s %12s %12s %8s" % ("", "bpf/req", "ap/req", "ap/bpf"))
eps = sorted({e for e, _ in bpf} | {e for e, _ in ap}, key=lambda e: -tot(bpf, lambda x, k: x == e))
for e in eps:
    b = tot(bpf, lambda x, k: x == e) / breq; a = tot(ap, lambda x, k: x == e) / areq
    print("  %-52s %12.3f %12.3f %8s" % (e, b, a, "%.2f" % (a / b) if b else "-"))
b = tot(bpf) / breq; a = tot(ap) / areq
print("  %-52s %12.3f %12.3f %8.2f" % ("total instances", b, a, a / b))

print("\nTop (entry point, class) by bpf, per request" + (" (classes ~ %s)" % cre.pattern if cre else ""))
keys = [k for k in bpf if not cre or cre.search(k[1])]
for key in sorted(keys, key=lambda k: -bpf[k])[:top]:
    b = bpf[key] / breq; a = ap.get(key, 0) / areq
    print("  %-50s %-58s %10.3f %10.3f %6s" % (key[0], key[1][:58], b, a, "%.2f" % (a / b) if b else "-"))

print("\nTop (entry point, class) by async-profiler not in the bpf top %d" % top)
shown = set(sorted(keys, key=lambda k: -bpf[k])[:top])
keys = [k for k in ap if (not cre or cre.search(k[1])) and k not in shown]
for key in sorted(keys, key=lambda k: -ap[k])[:top // 2]:
    b = bpf.get(key, 0) / breq; a = ap[key] / areq
    print("  %-50s %-58s %10.3f %10.3f %6s" % (key[0], key[1][:58], b, a, "%.2f" % (a / b) if b else "-"))
