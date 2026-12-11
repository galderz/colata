// Summarizes raw probe output (bpftrace map dump, or the identical format written by the gdb stand-in).
// Java port of probe-report.py; same arguments, same output.
//
// Usage: java probe/ProbeReport.java <raw-output> [perf-map]
//
// Input lines:
//   @alloc[<context>, <class>]: <count>
//   @c2_site[<class>, <return pc>]: <count>
//   cpid=<pid>
// The perf map (/tmp/perf-<pid>.map, written by -XX:+DumpPerfMapAtExit) resolves C2 return pcs to the compiled
// method (compilation unit) that contains the allocation.

import java.util.regex.Pattern;

record Key(String a, String b) {}
record Range(long start, long size, String name) {}

void main(String[] args) throws IOException {
    if (args.length < 1) {
        System.err.println("usage: ProbeReport.java <raw-output> [perf-map]");
        System.exit(2);
    }
    Pattern allocLine = Pattern.compile("@alloc\\[(.*), (.*)\\]: (\\d+)");
    Pattern siteLine = Pattern.compile("@c2_site\\[(.*), (\\d+)\\]: (\\d+)");
    // insertion-ordered counters: ties keep their first-seen order, as Python's Counter.most_common does
    Map<Key, Long> alloc = new LinkedHashMap<>();
    Map<Key, Long> sites = new LinkedHashMap<>();
    for (String l : Files.readAllLines(Path.of(args[0]))) {
        var m = allocLine.matcher(l);
        if (m.matches()) {
            alloc.merge(new Key(m.group(1).strip(), m.group(2).strip()), Long.parseLong(m.group(3)), Long::sum);
            continue;
        }
        m = siteLine.matcher(l);
        if (m.matches()) {
            sites.merge(new Key(m.group(1).strip(), String.valueOf(Long.parseLong(m.group(2)))), Long.parseLong(m.group(3)), Long::sum);
        }
    }
    List<Range> pmap = new ArrayList<>();
    if (args.length > 1) {
        for (String l : Files.readAllLines(Path.of(args[1]))) {
            String[] p = l.split(" ", 3);
            pmap.add(new Range(Long.parseUnsignedLong(p[0], 16), Long.parseUnsignedLong(p[1], 16), p[2]));
        }
    }

    Map<String, Long> byCtx = new LinkedHashMap<>();
    alloc.forEach((k, n) -> byCtx.merge(k.a(), n, Long::sum));
    long total = byCtx.values().stream().mapToLong(Long::longValue).sum();
    System.out.println("Instance allocations by HotSpot entry point (exact counts)");
    for (var e : mostCommon(byCtx, Integer.MAX_VALUE)) {
        System.out.printf(Locale.ROOT, "  %-48s %12d  %5.1f%%%n", e.getKey(), e.getValue(), 100.0 * e.getValue() / total);
    }
    System.out.println("\nTop (entry point, class)");
    for (var e : mostCommon(alloc, 12)) {
        System.out.printf(Locale.ROOT, "  %-48s %-36s %12d%n", e.getKey().a(), e.getKey().b().replace('/', '.'), e.getValue());
    }
    if (!sites.isEmpty()) {
        System.out.println("\nC2 allocation sites (OptoRuntime::new_instance_C) resolved to compiled methods");
        Map<Key, Long> agg = new LinkedHashMap<>();
        sites.forEach((k, n) -> agg.merge(new Key(k.a(), resolve(pmap, Long.parseLong(k.b()))), n, Long::sum));
        for (var e : mostCommon(agg, 10)) {
            System.out.printf(Locale.ROOT, "  %-24s %12d  in  %s%n", e.getKey().a().replace('/', '.'), e.getValue(), e.getKey().b());
        }
    }
}

<K> List<Map.Entry<K, Long>> mostCommon(Map<K, Long> counts, int limit) {
    // List.sort is stable, so equal counts stay in insertion order
    List<Map.Entry<K, Long>> entries = new ArrayList<>(counts.entrySet());
    entries.sort(Map.Entry.<K, Long>comparingByValue().reversed());
    return entries.subList(0, Math.min(limit, entries.size()));
}

String resolve(List<Range> pmap, long pc) {
    for (Range r : pmap) {
        if (r.start() <= pc && pc < r.start() + r.size()) {
            return r.name();
        }
    }
    return String.format("0x%x (unresolved)", pc);
}
