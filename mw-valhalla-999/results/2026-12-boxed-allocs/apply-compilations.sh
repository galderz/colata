#!/usr/bin/env bash
# Every compilation of VertxHttpServerMetrics$$Lambda.apply (sample::stop) in run bpf-2: full inlining trees and
# the allocations bpf recorded in each (pcs mapped to compile ids via the nmethod ranges in the LogCompilation log).
# Run from ~/e2e-runs; output: apply-compilations.txt
P=~/src/colata/mw-valhalla-999/inline-path.py
D=bpf-2; LOG=$D/compilation-pid26577.log
echo "# VertxHttpServerMetrics\$\$Lambda/0x000000009b66f800::apply (sample::stop), run bpf-2 (209,329 requests)"
echo
echo "## Compilations and allocations recorded by bpf in each"
echo "# (c2_site = OptoRuntime::new_instance_C called from this code; buf_site = store_value_type_fields_to_buf"
echo "#  called on return into this code; scope = SA debug info at the pc)"
python3 - "$LOG" "$D/target-host/bpf-alloc.quarkus3-jvm-0.raw" "$D/target-host/bpf-alloc.quarkus3-jvm-0.scopes" <<'PY'
import re, sys, collections
log, raw, scopes = sys.argv[1:]
meth = "VertxHttpServerMetrics$$Lambda/0x000000009b66f800 apply"
comp = {}   # id -> dict
for l in open(log):
    if meth not in l and not re.search(r"^<(make_not_entrant|uncommon_trap)", l): continue
    m = re.search(r"compile_id='(\d+)'", l)
    if not m: continue
    c = m.group(1); st = re.search(r"stamp='([^']+)'", l)
    if l.startswith("<nmethod ") and meth in l:
        a = int(re.search(r"address='0x([0-9a-f]+)'", l).group(1), 16); sz = int(re.search(r" size='(\d+)'", l).group(1))
        comp[c] = dict(level=re.search(r"level='(\d)'", l).group(1), installed=st.group(1), range=(a, a + sz), size=sz, end="-")
    elif l.startswith("<make_not_entrant") and c in comp:
        comp[c]["end"] = "%s (%s)" % (st.group(1), re.search(r"reason='([^']+)'", l).group(1))
klass, rows = {}, []
for l in open(raw):
    m = re.match(r'@klass\[(\d+)\]: (.*)$', l.rstrip())
    if m: klass[int(m.group(1))] = m.group(2).replace('/', '.')
    m = re.match(r'@(c2_site|buf_site)\[(\d+), (\d+)\]: (\d+)$', l.rstrip())
    if m: rows.append((m.group(1), int(m.group(2)), int(m.group(3)), int(m.group(4))))
sc = {int(f[0], 16): f[3] for f in (l.rstrip().split(' ', 3) for l in open(scopes)) if len(f) > 3}
print("%-7s %-5s %-10s %-26s %-8s %s" % ("compile", "level", "installed", "made not entrant", "nmethod", "allocations recorded at pcs in this nmethod"))
total = 0
for c in sorted(comp, key=int):
    d = comp[c]; a, b = d["range"]
    allocs = collections.Counter()
    for w, k, pc, n in rows:
        if a <= pc < b: allocs[(w, klass.get(k, hex(k)), hex(pc), sc.get(pc, "?"))] += n
    print("%-7s %-5s %-10s %-26s %-8s" % (c, d["level"], d["installed"] + "s", d["end"], "%d B" % d["size"]))
    for (w, k, pc, s), n in allocs.most_common():
        total += n if k == "java.lang.Long" else 0
        note = "" if k == "java.lang.Long" else "   <- garbled class name (known rare bpf issue)"
        print("          %9d  %-8s %-16s %s  at %s%s" % (n, w, k, pc, s, note))
print("Longs from this lambda in compiled code: %d (%.2f per request)" % (total, total / 209329))
PY
echo
echo "## Uncommon trap that invalidated compile 11370"
awk "/<uncommon_trap[^>]*compile_id='11370'/{p=1} p{print} p&&/<\/uncommon_trap>/{exit}" $LOG | sed -E "s/ (count|backedge_count|iicount|bytes)='[^']*'//g"
echo
echo "## Timer\$Sample::stop compilations (why 13268 does not inline it: InlineSmallCode = 2500)"
grep -E "^[0-9]+ +[0-9%]+ +.*Timer\\\$Sample::stop " $D/logc-i.txt
grep -E "^<nmethod [^>]*Timer\\\$Sample stop" $LOG | sed -E "s/.*compile_id='([0-9]+)'.*level='([0-9])'.*stamp='([^']+)'.*/  compile \1 level \2 installed at \3s/"
echo
echo "## Full inlining trees of the two C2 compilations"
echo "\$ inline-path.py $D/logc-i.txt 11370 '.'"; python3 $P $D/logc-i.txt 11370 '.'
echo "\$ inline-path.py $D/logc-i.txt 13268 '.'"; python3 $P $D/logc-i.txt 13268 '.'
echo "## C1 compilations (for completeness)"
echo "\$ inline-path.py $D/logc-i.txt 'VertxHttpServerMetrics\$\$Lambda.*::apply' '.' (tiers 2 and 3)"
python3 $P $D/logc-i.txt 'VertxHttpServerMetrics\$\$Lambda.*::apply' '.' | awk '/^[0-9]+ +[23] /{p=1} /^[0-9]+ +4 /{p=0} p'
