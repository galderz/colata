#!/usr/bin/env python3
"""Show the part of a C2 inlining tree that leads to given callees.

usage: inline-path.py <logc -i output> <selector> <callee regex> [--children[=N]] [--log <LogCompilation log>]

<logc -i output> is `java -jar logc.jar -i <hotspot LogCompilation log>` (jdk/src/utils/LogCompilation).
<selector> picks the compilations:
  <compile id>        one compilation (e.g. 9376)
  0x<address>         the compilation(s) whose nmethod [address, address+size) in the LogCompilation log
                      (given with --log) contains this address: an nmethod start (as printed by
                      bpf-alloc.sh scopes) or any pc inside it, e.g. a return pc recorded by bpf. Code cache
                      space is reused after an nmethod is freed, so several compilations can have covered
                      the same pc over the run: all are listed, in installation order; then the pc alone
                      does not identify the code that allocated.
  <regex>             every compilation whose header line matches (all tiers, all recompilations)
Prints, for each selected compilation,
the call sites (with the inlining decision and reason) on the paths from the root to every call site
whose line matches <callee regex>. With --children[=N], also the call sites inlined into the matched
sites, N levels deep (default 1). After each compilation, its make_not_entrant events (if any) show
whether the code was later invalidated, i.e. whether it can still be the code that allocates at the end.
"""
import re, sys

argv = sys.argv[1:]
log = None
if "--log" in argv:
    i = argv.index("--log"); log = argv[i + 1]; del argv[i:i + 2]
args = [a for a in argv if not a.startswith("--")]
children = 0
for a in sys.argv:
    if a.startswith("--children"): children = int(a.split("=")[1]) if "=" in a else 1
src, sel, callee = args[0], args[1], re.compile(args[2])
header = re.compile(r'^(\d+) +(\S+) +(.*)$')   # "<id> <level/flags> <method> ..."

not_entrant = {}   # compile id -> ["<id> make_not_entrant: <reason>", ...]
def compiles():
    cur = None
    for line in open(src):
        line = line.rstrip('\n')
        if not line.startswith(' '):
            if cur: yield cur
            m = re.match(r'^(\d+) make_not_entrant', line)
            if m: not_entrant.setdefault(m.group(1), []).append(line)
            m = header.match(line)
            cur = (m.group(1), line, []) if m and '::' in line else None
            continue
        if cur is not None: cur[2].append(line)
    if cur: yield cur

ids = None
if sel.startswith("0x"):
    if not log: sys.exit("an nmethod address needs --log <LogCompilation log>")
    want = int(sel, 16); ids = []
    for l in open(log):
        if l.startswith("<nmethod "):
            m = re.search(r"address='0x([0-9a-f]+)'", l); z = re.search(r" size='(\d+)'", l)
            if m and z and int(m.group(1), 16) <= want < int(m.group(1), 16) + int(z.group(1)):
                cid = re.search(r"compile_id='(\d+)'", l).group(1)
                lvl = re.search(r"level='(\d+)'", l)
                stamp = re.search(r"stamp='([^']+)'", l)
                ids.append(cid)
                print("# %s is in nmethod 0x%s of compile %s (level %s, installed at %ss)"
                      % (sel, m.group(1), cid, lvl.group(1) if lvl else "?", stamp.group(1) if stamp else "?"))
    if not ids: sys.exit("no <nmethod> with address %s in %s" % (sel, log))
    if len(ids) > 1: print("# WARNING: %d nmethods covered this address over the run (code cache reuse)" % len(ids))
elif sel.isdigit():
    ids = [sel]
sel_re = None if ids is not None else re.compile(sel)
pending = []
for cid, head, body in compiles():
    if ids is not None and cid not in ids: continue
    if sel_re is not None and not sel_re.search(head): continue
    # only call-site lines ("@ bci ...") form the tree; "type profile" lines belong to the previous site
    nodes = []  # (indent, line)
    for l in body:
        ind = len(l) - len(l.lstrip(' '))
        nodes.append((ind, l))
    keep = set()
    for i, (ind, l) in enumerate(nodes):
        if l.lstrip().startswith('@') and callee.search(l):
            keep.add(i)
            # ancestors: walk back to the closest line with smaller indentation, repeatedly
            want = ind
            for j in range(i - 1, -1, -1):
                if nodes[j][0] < want and nodes[j][1].lstrip().startswith('@'):
                    keep.add(j); want = nodes[j][0]
            if children:
                for j in range(i + 1, len(nodes)):
                    if nodes[j][0] <= ind: break
                    if nodes[j][0] <= ind + 2 * children: keep.add(j)
            # the "type profile" line right after a site
            if i + 1 < len(nodes) and 'type profile' in nodes[i + 1][1]: keep.add(i + 1)
    if not keep: continue
    pending.append((cid, head, [re.sub(r' \(end time: [^)]*\)', '', nodes[i][1]) for i in sorted(keep)]))
# make_not_entrant lines come after the compilation in the log: print once everything is read
for cid, head, lines in pending:
    print(head)
    for l in lines: print(l)
    for l in not_entrant.get(cid, []): print("  -> " + l)
    print()
