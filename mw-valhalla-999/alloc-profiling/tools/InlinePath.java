// Shows the part of a C2 inlining tree that leads to given callees. Java port of inline-path.py (archived in
// archive-2026-12-pre-reorg/); same arguments, same output.
//
// Usage: java alloc-profiling/tools/InlinePath.java <logc -i output> <selector> <callee regex>
//            [--children[=N]] [--log <LogCompilation log>]
//
// <logc -i output> is `java -jar logc.jar -i <hotspot LogCompilation log>` (jdk/src/utils/LogCompilation).
// <selector> picks the compilations:
//   <compile id>   one compilation (e.g. 9376)
//   0x<address>    the compilation(s) whose nmethod [address, address+size) in the LogCompilation log (given with
//                  --log) contains this address: an nmethod start (as printed by bpf-alloc.sh scopes) or any pc
//                  inside it, e.g. a return pc recorded by bpf. Code cache space is reused after an nmethod is
//                  freed, so several compilations can have covered the same pc over the run: all are listed, in
//                  installation order; then the pc alone does not identify the code that allocated.
//   <regex>        every compilation whose header line matches (all tiers, all recompilations)
// Prints, for each selected compilation, the call sites (with the inlining decision and reason) on the paths from
// the root to every call site whose line matches <callee regex>. With --children[=N], also the call sites inlined
// into the matched sites, N levels deep (default 1). After each compilation, its make_not_entrant events (if any)
// show whether the code was later invalidated, i.e. whether it can still be the code that allocates at the end.

import java.util.regex.Pattern;

record Compilation(String id, String header, List<String> body) {}

static final Pattern HEADER = Pattern.compile("^(\\d+) +(\\S+) +(.*)$");
static final Pattern NOT_ENTRANT = Pattern.compile("^(\\d+) make_not_entrant.*");
static final Pattern END_TIME = Pattern.compile(" \\(end time: [^)]*\\)");

void main(String[] argv) throws IOException {
    List<String> argList = new ArrayList<>(List.of(argv));
    String log = null;
    int li = argList.indexOf("--log");
    if (li >= 0) {
        log = argList.get(li + 1);
        argList.subList(li, li + 2).clear();
    }
    int children = 0;
    for (String a : argv) {
        if (a.startsWith("--children")) {
            children = a.contains("=") ? Integer.parseInt(a.substring(a.indexOf('=') + 1)) : 1;
        }
    }
    List<String> args = argList.stream().filter(a -> !a.startsWith("--")).toList();
    if (args.size() < 3) {
        System.err.println("usage: InlinePath.java <logc -i output> <selector> <callee regex> [--children[=N]] [--log <log>]");
        System.exit(2);
    }
    String src = args.get(0), sel = args.get(1);
    Pattern callee = Pattern.compile(args.get(2));

    Map<String, List<String>> notEntrant = new HashMap<>();
    List<Compilation> compilations = new ArrayList<>();
    Compilation cur = null;
    for (String line : Files.readAllLines(Path.of(src))) {
        if (!line.startsWith(" ")) {
            if (cur != null) {
                compilations.add(cur);
            }
            var ne = NOT_ENTRANT.matcher(line);
            if (ne.matches()) {
                notEntrant.computeIfAbsent(ne.group(1), k -> new ArrayList<>()).add(line);
            }
            var h = HEADER.matcher(line);
            cur = h.matches() && line.contains("::") ? new Compilation(h.group(1), line, new ArrayList<>()) : null;
            continue;
        }
        if (cur != null) {
            cur.body().add(line);
        }
    }
    if (cur != null) {
        compilations.add(cur);
    }

    List<String> ids = null;
    if (sel.startsWith("0x")) {
        if (log == null) {
            System.err.println("an nmethod address needs --log <LogCompilation log>");
            System.exit(1);
        }
        long want = Long.parseUnsignedLong(sel.substring(2), 16);
        ids = new ArrayList<>();
        Pattern address = Pattern.compile("address='0x([0-9a-f]+)'"), size = Pattern.compile(" size='(\\d+)'");
        Pattern cid = Pattern.compile("compile_id='(\\d+)'"), level = Pattern.compile("level='(\\d+)'");
        Pattern stamp = Pattern.compile("stamp='([^']+)'");
        for (String l : Files.readAllLines(Path.of(log))) {
            if (!l.startsWith("<nmethod ")) {
                continue;
            }
            var m = address.matcher(l);
            var z = size.matcher(l);
            if (m.find() && z.find()) {
                long start = Long.parseUnsignedLong(m.group(1), 16);
                if (start <= want && want < start + Long.parseLong(z.group(1))) {
                    var c = cid.matcher(l);
                    c.find();
                    var lv = level.matcher(l);
                    var st = stamp.matcher(l);
                    ids.add(c.group(1));
                    System.out.printf("# %s is in nmethod 0x%s of compile %s (level %s, installed at %ss)%n", sel,
                            m.group(1), c.group(1), lv.find() ? lv.group(1) : "?", st.find() ? st.group(1) : "?");
                }
            }
        }
        if (ids.isEmpty()) {
            System.err.println("no <nmethod> with address " + sel + " in " + log);
            System.exit(1);
        }
        if (ids.size() > 1) {
            System.out.println("# WARNING: " + ids.size() + " nmethods covered this address over the run (code cache reuse)");
        }
    } else if (!sel.isEmpty() && sel.chars().allMatch(Character::isDigit)) {
        ids = List.of(sel);
    }
    Pattern selRe = ids != null ? null : Pattern.compile(sel);

    record Pending(String id, String header, List<String> lines) {}
    List<Pending> pending = new ArrayList<>();
    for (Compilation c : compilations) {
        if (ids != null && !ids.contains(c.id())) {
            continue;
        }
        if (selRe != null && !selRe.matcher(c.header()).find()) {
            continue;
        }
        // only call-site lines ("@ bci ...") form the tree; "type profile" lines belong to the previous site
        List<String> lines = c.body();
        int[] indent = lines.stream().mapToInt(l -> l.length() - l.replaceFirst("^ +", "").length()).toArray();
        TreeSet<Integer> keep = new TreeSet<>();
        for (int i = 0; i < lines.size(); i++) {
            String l = lines.get(i);
            if (!(l.strip().startsWith("@") && callee.matcher(l).find())) {
                continue;
            }
            keep.add(i);
            // ancestors: walk back to the closest site line with smaller indentation, repeatedly
            int want = indent[i];
            for (int j = i - 1; j >= 0; j--) {
                if (indent[j] < want && lines.get(j).strip().startsWith("@")) {
                    keep.add(j);
                    want = indent[j];
                }
            }
            if (children > 0) {
                for (int j = i + 1; j < lines.size(); j++) {
                    if (indent[j] <= indent[i]) {
                        break;
                    }
                    if (indent[j] <= indent[i] + 2 * children) {
                        keep.add(j);
                    }
                }
            }
            if (i + 1 < lines.size() && lines.get(i + 1).contains("type profile")) {
                keep.add(i + 1);
            }
        }
        if (keep.isEmpty()) {
            continue;
        }
        pending.add(new Pending(c.id(), c.header(),
                keep.stream().map(i -> END_TIME.matcher(lines.get(i)).replaceAll("")).toList()));
    }
    // make_not_entrant lines come after the compilation in the log: print once everything is read
    for (Pending p : pending) {
        System.out.println(p.header());
        p.lines().forEach(System.out::println);
        notEntrant.getOrDefault(p.id(), List.of()).forEach(l -> System.out.println("  -> " + l));
        System.out.println();
    }
}
