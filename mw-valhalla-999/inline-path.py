#!/usr/bin/env python3
"""Show the part of a C2 inlining tree that leads to given callees.

usage: inline-path.py <logc -i output> <compile id | method regex> <callee regex> [--children[=N]]

<logc -i output> is `java -jar logc.jar -i <hotspot LogCompilation log>` (jdk/src/utils/LogCompilation).
Selects compilations by compile id or by a regex on the compiled method's line, and prints, for each,
the call sites (with the inlining decision and reason) on the paths from the root to every call site
whose line matches <callee regex>. With --children[=N], also the call sites inlined into the matched
sites, N levels deep (default 1).
"""
import re, sys

args = [a for a in sys.argv[1:] if not a.startswith("--")]
children = 0
for a in sys.argv:
    if a.startswith("--children"): children = int(a.split("=")[1]) if "=" in a else 1
src, sel, callee = args[0], args[1], re.compile(args[2])
header = re.compile(r'^(\d+) +(\S+) +(.*)$')   # "<id> <level/flags> <method> ..."

def compiles():
    cur = None
    for line in open(src):
        line = line.rstrip('\n')
        if not line.startswith(' '):
            if cur: yield cur
            m = header.match(line)
            cur = (m.group(1), line, []) if m and '::' in line else None
            continue
        if cur is not None: cur[2].append(line)
    if cur: yield cur

sel_re = None if sel.isdigit() else re.compile(sel)
for cid, head, body in compiles():
    if sel_re is None and cid != sel: continue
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
    print(head)
    for i in sorted(keep):
        print(re.sub(r' \(end time: [^)]*\)', '', nodes[i][1]))
    print()
