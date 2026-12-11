// Compares runs of two variants and writes compare.md (to copy elsewhere) and compare.html (self-contained,
// interactive: per-run strip plots, allocation deltas, sortable and filterable tables) from the same data.
//
// Usage: java -cp "$(tools/jjq.sh)" tools/Compare.java --a <run dir>... --b <run dir>... --out <dir>
//            [--top <n>] [--bpf-report <file>] [--template <compare.html.template>]
//
// A run directory is what run-benchmark.sh writes: run.json, harness/ (metrics.json, Hyperfoil all.json) and, for
// Epsilon runs, heapdump-stats.<name>.start.txt / .end.txt. Read by mode (throughput and RSS of profiled or Epsilon
// runs are distorted, so only perf runs report them):
//   perf     throughput, RSS and time to first request from metrics.json (one value per harness iteration)
//   epsilon  instances per class allocated between the two heap dumps, divided by the requests of the same window
//            (window steady: the loadTest phase; window load: warm-up and loadTest)
//   bpf      the text of --bpf-report (AllocDiff in the harness), included as is
// Runs whose status is not ok are left out, with a warning. Setup differences other than the variant's own
// Hibernate change are reported as warnings: a comparison should change one thing.

import io.hyperfoil.tools.jjq.JqProgram;
import io.hyperfoil.tools.jjq.value.JqValue;
import io.hyperfoil.tools.jjq.value.JqValues;
import java.util.regex.Pattern;
import java.util.stream.Stream;

record Metric(String key, String label, String unit, boolean higherIsBetter, String jq) {}

static final List<Metric> METRICS = List.of(
        new Metric("throughput", "Throughput", "req/s", true, "[.results[].load.throughput[]]"),
        new Metric("rss_load", "RSS after load", "MiB", false, "[.results[].load.rss[]]"),
        new Metric("rss_startup", "RSS at startup", "MiB", false, "[.results[].rss.startup[]]"),
        new Metric("rss_first_request", "RSS after first request", "MiB", false, "[.results[].rss.firstRequest[]]"),
        new Metric("time_to_first_request", "Time to first request", "ms", false, "[.results[].startup.timings[]]"),
        new Metric("density", "Throughput density", "req/s per MiB", true, "[.results[].load.throughputDensity[]]"),
        new Metric("request_timeouts", "Request timeouts", "count", false, "[.results[].load.requestTimeouts[]]"),
        new Metric("app_errors", "App errors", "count", false, "[.results[].load.appErrors[]]"));

// setup keys that should be equal on both sides; the variant name, Hibernate source and class lists may differ
static final List<String> SETUP_KEYS = List.of(
        ".mode", ".window", ".env", ".host", ".kernel", ".variant.QUARKUS_REF", ".variant.LIB_PREVIEW",
        ".variant.APP_PREVIEW", ".variant.RUN_PREVIEW", ".build.quarkus.sha", ".build.jdk.sha", ".jdk.java28",
        ".harness.sha");

static final Pattern ROW = Pattern.compile("^\\s*([\\d,]+)\\s+([\\d,]+)\\s+([\\d,]+)\\s+(\\S.*?)\\s*$");
static final Pattern ARRAY = Pattern.compile("^(.*)\\[\\d+]$");

class Run {
    Path dir;
    String id;
    JqValue manifest;
    String status;
    Map<String, List<Double>> metrics = new LinkedHashMap<>();
    double requests = Double.NaN;
    Map<String, Double> allocDelta;   // class -> instances allocated in the window
}

void main(String[] args) throws Exception {
    List<Path> a = new ArrayList<>(), b = new ArrayList<>();
    Path out = null, bpfReport = null, template = Path.of("tools", "compare.html.template");
    int top = 25;
    List<Path> current = null;
    for (int i = 0; i < args.length; i++) {
        switch (args[i]) {
            case "--a" -> current = a;
            case "--b" -> current = b;
            case "--out" -> { out = Path.of(args[++i]); current = null; }
            case "--top" -> { top = Integer.parseInt(args[++i]); current = null; }
            case "--bpf-report" -> { bpfReport = Path.of(args[++i]); current = null; }
            case "--template" -> { template = Path.of(args[++i]); current = null; }
            default -> {
                if (current == null) {
                    throw new IllegalArgumentException("unexpected argument " + args[i]);
                }
                current.add(Path.of(args[i]));
            }
        }
    }
    if (a.isEmpty() || b.isEmpty() || out == null) {
        System.err.println("usage: Compare.java --a <run dir>... --b <run dir>... --out <dir> [--top n] [--bpf-report f]");
        System.exit(2);
    }
    List<String> warnings = new ArrayList<>();
    List<Run> runsA = load(a, warnings), runsB = load(b, warnings);
    if (runsA.isEmpty() || runsB.isEmpty()) {
        warnings.forEach(w -> System.err.println("WARNING: " + w));
        throw new IllegalStateException("no successful runs on one side");
    }
    String nameA = str(runsA.getFirst().manifest, ".variant.name"), nameB = str(runsB.getFirst().manifest, ".variant.name");
    sameVariant(runsA, nameA, "A", warnings);
    sameVariant(runsB, nameB, "B", warnings);
    setupDifferences(runsA, runsB, warnings);

    Map<String, Object> data = new LinkedHashMap<>();
    data.put("title", nameA + " vs " + nameB);
    data.put("generated", java.time.LocalDateTime.now().withNano(0).toString().replace('T', ' '));
    data.put("mode", str(runsA.getFirst().manifest, ".mode"));
    data.put("window", str(runsA.getFirst().manifest, ".window"));
    data.put("variants", List.of(variantInfo("A", nameA, runsA), variantInfo("B", nameB, runsB)));
    data.put("warnings", warnings);
    data.put("metrics", metricRows(runsA, runsB));
    data.put("allocations", allocationRows(runsA, runsB, watchClasses(runsA, runsB), top));
    data.put("runs", runRows(runsA, "A", nameA, runsB, "B", nameB));
    data.put("bpf", bpfReport == null ? "" : Files.readString(bpfReport));

    Files.createDirectories(out);
    String md = markdown(data);
    Files.writeString(out.resolve("compare.md"), md);
    Files.writeString(out.resolve("compare.html"), html(data, template));
    new PrintStream(new FileOutputStream(FileDescriptor.out), true, java.nio.charset.StandardCharsets.UTF_8).print(md);
    System.err.println("compare: " + out.resolve("compare.md") + " and " + out.resolve("compare.html"));
}

// ── loading ──────────────────────────────────────────────────────────────────

List<Run> load(List<Path> dirs, List<String> warnings) throws IOException {
    List<Run> runs = new ArrayList<>();
    for (Path dir : dirs) {
        Path manifest = dir.resolve("run.json");
        if (!Files.exists(manifest)) {
            warnings.add(dir + ": no run.json, left out");
            continue;
        }
        Run run = new Run();
        run.dir = dir;
        run.manifest = JqValues.parse(Files.readString(manifest));
        run.id = str(run.manifest, ".run_id");
        run.status = str(run.manifest, ".status");
        if (!"ok".equals(run.status)) {
            warnings.add(run.id + ": status " + run.status + ", left out");
            continue;
        }
        String mode = str(run.manifest, ".mode");
        Optional<Path> metrics = "perf".equals(mode) ? find(dir, "metrics.json") : Optional.empty();
        if (metrics.isPresent()) {
            JqValue m = JqValues.parse(Files.readString(metrics.get()));
            for (Metric metric : METRICS) {
                List<Double> values = new ArrayList<>();
                for (JqValue v : JqProgram.compile(metric.jq()).apply(m).asList()) {
                    Double d = v.tryDouble();
                    if (d != null) {
                        values.add(d);
                    }
                }
                if (!values.isEmpty()) {
                    run.metrics.put(metric.key(), values);
                }
            }
        }
        String window = str(run.manifest, ".window");
        String phases = "steady".equals(window) ? "select(.phase == \"loadTest\")" : ".";
        double requests = 0;
        boolean found = false;
        for (Path all : findAll(dir, "all.json")) {
            JqValue v = JqProgram.compile("[.stats[] | " + phases + " | .total.summary.requestCount] | add")
                    .apply(JqValues.parse(Files.readString(all)));
            if (v.isNumber()) {
                requests += v.doubleValue();
                found = true;
            }
        }
        if (found) {
            run.requests = requests;
        }
        Optional<Path> start = findGlob(dir, "heapdump-stats.*.start.txt");
        Optional<Path> end = findGlob(dir, "heapdump-stats.*.end.txt");
        if ("epsilon".equals(mode) && start.isPresent() && end.isPresent()) {
            Map<String, Long> s = histogram(start.get()), e = histogram(end.get());
            Map<String, Double> delta = new HashMap<>();
            e.forEach((k, v) -> delta.put(k, (double) (v - s.getOrDefault(k, 0L))));
            run.allocDelta = delta;
            if (!found) {
                warnings.add(run.id + ": heap stats but no Hyperfoil all.json, allocations are not per request");
            }
        }
        runs.add(run);
    }
    return runs;
}

// first table of `jol-cli heapdump-stats` output; arrays of any length are merged into "<type>[]"
Map<String, Long> histogram(Path file) throws IOException {
    Map<String, Long> counts = new HashMap<>();
    boolean inTable = false, seenHeader = false;
    for (String line : Files.readAllLines(file)) {
        if (line.startsWith("=== Class Histogram")) {
            if (seenHeader) {
                break;
            }
            seenHeader = true;
            continue;
        }
        if (!seenHeader) {
            continue;
        }
        if (line.startsWith("-----")) {
            if (inTable) {
                break;
            }
            inTable = true;
            continue;
        }
        if (!inTable) {
            continue;
        }
        var m = ROW.matcher(line);
        if (m.matches()) {
            String name = m.group(4);
            var array = ARRAY.matcher(name);
            if (array.matches()) {
                name = array.group(1) + "[]";
            }
            counts.merge(name, Long.parseLong(m.group(1).replace(",", "")), Long::sum);
        }
    }
    if (!inTable) {
        throw new IllegalStateException(file + ": no class histogram table");
    }
    return counts;
}

Optional<Path> find(Path dir, String name) throws IOException {
    return findAll(dir, name).stream().findFirst();
}

List<Path> findAll(Path dir, String name) throws IOException {
    try (Stream<Path> s = Files.walk(dir)) {
        return s.filter(p -> p.getFileName().toString().equals(name)).sorted().toList();
    }
}

Optional<Path> findGlob(Path dir, String glob) throws IOException {
    var matcher = dir.getFileSystem().getPathMatcher("glob:" + glob);
    try (Stream<Path> s = Files.list(dir)) {
        return s.filter(p -> matcher.matches(p.getFileName())).sorted().findFirst();
    }
}

String str(JqValue json, String path) {
    List<JqValue> r = JqProgram.compile(path).applyAll(json);
    if (r.isEmpty() || r.getFirst().isNull()) {
        return "";
    }
    return r.getFirst().asText();
}

// ── checks ───────────────────────────────────────────────────────────────────

void sameVariant(List<Run> runs, String name, String side, List<String> warnings) {
    for (Run r : runs) {
        if (!name.equals(str(r.manifest, ".variant.name"))) {
            warnings.add("side " + side + " mixes variants: " + r.id + " is " + str(r.manifest, ".variant.name"));
        }
    }
}

void setupDifferences(List<Run> a, List<Run> b, List<String> warnings) {
    for (String key : SETUP_KEYS) {
        Set<String> values = new TreeSet<>();
        Stream.concat(a.stream(), b.stream()).forEach(r -> values.add(str(r.manifest, key)));
        if (values.size() > 1) {
            warnings.add("runs differ in " + key.substring(1) + ": " + String.join(" | ", values));
        }
    }
}

// ── data model ───────────────────────────────────────────────────────────────

Map<String, Object> variantInfo(String side, String name, List<Run> runs) {
    JqValue m = runs.getFirst().manifest;
    Map<String, Object> v = new LinkedHashMap<>();
    v.put("side", side);
    v.put("name", name);
    v.put("runs", runs.stream().map(r -> r.id).toList());
    v.put("hibernate", str(m, ".build.hibernate.version") + " (" + str(m, ".build.hibernate.ref") + " @ "
            + abbrev(str(m, ".build.hibernate.sha")) + ")");
    v.put("quarkus", abbrev(str(m, ".build.quarkus.sha")));
    v.put("jdk", str(m, ".jdk.java28"));
    v.put("preview", "lib " + str(m, ".variant.LIB_PREVIEW") + ", app " + str(m, ".variant.APP_PREVIEW")
            + ", run " + str(m, ".variant.RUN_PREVIEW"));
    v.put("valueClasses", str(m, ".variant.VALUE_CLASSES"));
    v.put("harness", abbrev(str(m, ".harness.sha")) + " (" + str(m, ".harness.branch") + ")");
    return v;
}

String abbrev(String sha) {
    return sha.length() > 10 ? sha.substring(0, 10) : sha;
}

Map<String, Object> stats(List<Double> values) {
    Map<String, Object> s = new LinkedHashMap<>();
    s.put("n", values.size());
    s.put("mean", values.stream().mapToDouble(Double::doubleValue).average().orElse(Double.NaN));
    s.put("min", values.stream().mapToDouble(Double::doubleValue).min().orElse(Double.NaN));
    s.put("max", values.stream().mapToDouble(Double::doubleValue).max().orElse(Double.NaN));
    s.put("values", values);
    return s;
}

String spread(List<Double> a, List<Double> b) {
    if (a.size() < 2 || b.size() < 2) {
        return "n<2";
    }
    double aMin = Collections.min(a), aMax = Collections.max(a), bMin = Collections.min(b), bMax = Collections.max(b);
    return aMax < bMin || bMax < aMin ? "outside" : "within";
}

List<Map<String, Object>> metricRows(List<Run> a, List<Run> b) {
    List<Map<String, Object>> rows = new ArrayList<>();
    for (Metric metric : METRICS) {
        List<Double> va = new ArrayList<>(), vb = new ArrayList<>();
        List<String> ia = new ArrayList<>(), ib = new ArrayList<>();
        for (Run r : a) {
            for (Double d : r.metrics.getOrDefault(metric.key(), List.of())) { va.add(d); ia.add(r.id); }
        }
        for (Run r : b) {
            for (Double d : r.metrics.getOrDefault(metric.key(), List.of())) { vb.add(d); ib.add(r.id); }
        }
        if (va.isEmpty() || vb.isEmpty()) {
            continue;
        }
        Map<String, Object> row = new LinkedHashMap<>();
        row.put("key", metric.key());
        row.put("label", metric.label());
        row.put("unit", metric.unit());
        row.put("higherIsBetter", metric.higherIsBetter());
        row.put("a", stats(va));
        row.put("b", stats(vb));
        row.put("aRuns", ia);
        row.put("bRuns", ib);
        double ma = (double) stats(va).get("mean"), mb = (double) stats(vb).get("mean");
        row.put("delta", mb - ma);
        row.put("deltaPct", ma == 0 ? null : (mb - ma) / ma * 100);
        row.put("spread", spread(va, vb));
        rows.add(row);
    }
    return rows;
}

Set<String> watchClasses(List<Run> a, List<Run> b) {
    Set<String> watch = new LinkedHashSet<>();
    for (Run r : Stream.concat(a.stream(), b.stream()).toList()) {
        for (String c : str(r.manifest, ".variant.WATCH_CLASSES").split(",")) {
            if (!c.isBlank()) {
                watch.add(c.trim());
            }
        }
    }
    return watch;
}

List<Double> perRequest(List<Run> runs, String cls) {
    List<Double> v = new ArrayList<>();
    for (Run r : runs) {
        if (r.allocDelta != null && !Double.isNaN(r.requests) && r.requests > 0) {
            v.add(r.allocDelta.getOrDefault(cls, 0.0) / r.requests);
        }
    }
    return v;
}

Map<String, Object> allocationRows(List<Run> a, List<Run> b, Set<String> watch, int top) {
    Map<String, Object> result = new LinkedHashMap<>();
    boolean any = Stream.concat(a.stream(), b.stream()).anyMatch(r -> r.allocDelta != null && r.requests > 0);
    if (!any) {
        result.put("rows", List.of());
        return result;
    }
    Set<String> classes = new TreeSet<>();
    Stream.concat(a.stream(), b.stream()).filter(r -> r.allocDelta != null).forEach(r -> classes.addAll(r.allocDelta.keySet()));
    List<Map<String, Object>> all = new ArrayList<>();
    for (String cls : classes) {
        List<Double> va = perRequest(a, cls), vb = perRequest(b, cls);
        if (va.isEmpty() || vb.isEmpty()) {
            continue;
        }
        Map<String, Object> row = new LinkedHashMap<>();
        row.put("class", cls);
        row.put("watched", watch.contains(cls));
        row.put("a", stats(va));
        row.put("b", stats(vb));
        double ma = (double) stats(va).get("mean"), mb = (double) stats(vb).get("mean");
        row.put("delta", mb - ma);
        row.put("deltaPct", ma == 0 ? null : (mb - ma) / ma * 100);
        row.put("spread", spread(va, vb));
        all.add(row);
    }
    Comparator<Map<String, Object>> byDelta = Comparator.comparingDouble(r -> -Math.abs((double) r.get("delta")));
    List<Map<String, Object>> rows = new ArrayList<>();
    for (String w : watch) {
        all.stream().filter(r -> r.get("class").equals(w)).findFirst().ifPresentOrElse(rows::add, () -> {
            Map<String, Object> missing = new LinkedHashMap<>();
            missing.put("class", w);
            missing.put("watched", true);
            missing.put("missing", true);
            rows.add(missing);
        });
    }
    all.stream().filter(r -> !watch.contains((String) r.get("class"))).sorted(byDelta).limit(top).forEach(rows::add);
    result.put("rows", rows);
    result.put("classesCompared", all.size());
    result.put("requestsA", a.stream().map(r -> r.requests).toList());
    result.put("requestsB", b.stream().map(r -> r.requests).toList());
    double totalA = a.stream().filter(r -> r.allocDelta != null && r.requests > 0)
            .mapToDouble(r -> r.allocDelta.values().stream().mapToDouble(Double::doubleValue).sum() / r.requests).average().orElse(Double.NaN);
    double totalB = b.stream().filter(r -> r.allocDelta != null && r.requests > 0)
            .mapToDouble(r -> r.allocDelta.values().stream().mapToDouble(Double::doubleValue).sum() / r.requests).average().orElse(Double.NaN);
    result.put("totalA", totalA);
    result.put("totalB", totalB);
    return result;
}

List<Map<String, Object>> runRows(List<Run> a, String sa, String na, List<Run> b, String sb, String nb) {
    List<Map<String, Object>> rows = new ArrayList<>();
    for (Run r : a) rows.add(runRow(r, sa, na));
    for (Run r : b) rows.add(runRow(r, sb, nb));
    return rows;
}

Map<String, Object> runRow(Run r, String side, String name) {
    Map<String, Object> row = new LinkedHashMap<>();
    row.put("side", side);
    row.put("variant", name);
    row.put("id", r.id);
    row.put("dir", r.dir.toString());
    row.put("durationMin", Math.round(Double.parseDouble(orZero(str(r.manifest, ".duration_s"))) / 6.0) / 10.0);
    row.put("requests", Double.isNaN(r.requests) ? null : r.requests);
    row.put("throughput", r.metrics.containsKey("throughput") ? r.metrics.get("throughput").getFirst() : null);
    row.put("rssLoad", r.metrics.containsKey("rss_load") ? r.metrics.get("rss_load").getFirst() : null);
    return row;
}

String orZero(String s) {
    return s.isEmpty() ? "0" : s;
}

// ── Markdown ─────────────────────────────────────────────────────────────────

@SuppressWarnings("unchecked")
String markdown(Map<String, Object> d) {
    var va = (Map<String, Object>) ((List<?>) d.get("variants")).get(0);
    var vb = (Map<String, Object>) ((List<?>) d.get("variants")).get(1);
    StringBuilder s = new StringBuilder();
    s.append("# ").append(d.get("title")).append("\n\n");
    s.append("Generated ").append(d.get("generated")).append(" by compare.sh: mode ").append(d.get("mode"))
            .append(", window ").append(d.get("window")).append(", A = ").append(va.get("name"))
            .append(" (").append(((List<?>) va.get("runs")).size()).append(" runs), B = ").append(vb.get("name"))
            .append(" (").append(((List<?>) vb.get("runs")).size()).append(" runs).\n\n");
    var warnings = (List<String>) d.get("warnings");
    if (warnings.isEmpty()) {
        s.append("Setup check: the runs differ only in the variant's Hibernate source.\n\n");
    } else {
        s.append("**Warnings**\n\n");
        warnings.forEach(w -> s.append("- ").append(w).append('\n'));
        s.append('\n');
    }
    s.append("## Setup\n\n| | A: ").append(va.get("name")).append(" | B: ").append(vb.get("name")).append(" |\n| --- | --- | --- |\n");
    for (String k : List.of("hibernate", "valueClasses", "quarkus", "preview", "jdk", "harness")) {
        s.append("| ").append(k).append(" | ").append(va.get(k)).append(" | ").append(vb.get(k)).append(" |\n");
    }
    s.append('\n');

    var metrics = (List<Map<String, Object>>) d.get("metrics");
    if (!metrics.isEmpty()) {
        s.append("## Throughput and RSS\n\n");
        s.append("Mean over runs, min–max in brackets. Spread `within`: the ranges overlap, so the difference is not ")
                .append("measured; `outside`: they do not; `n<2`: too few runs to tell.\n\n");
        s.append("| Metric | A | B | Δ | Δ % | Spread |\n| --- | ---: | ---: | ---: | ---: | --- |\n");
        for (var m : metrics) {
            s.append("| ").append(m.get("label")).append(" (").append(m.get("unit")).append(") | ")
                    .append(statCell((Map<String, Object>) m.get("a"), 1)).append(" | ")
                    .append(statCell((Map<String, Object>) m.get("b"), 1)).append(" | ")
                    .append(signed((double) m.get("delta"), 1)).append(" | ")
                    .append(m.get("deltaPct") == null ? "" : signed((double) m.get("deltaPct"), 1) + "%").append(" | ")
                    .append(m.get("spread")).append(" |\n");
        }
        s.append('\n');
    }

    var alloc = (Map<String, Object>) d.get("allocations");
    var rows = (List<Map<String, Object>>) alloc.get("rows");
    if (!rows.isEmpty()) {
        s.append("## Allocations per request (Epsilon heap dumps)\n\n");
        s.append("Instances allocated between the two dumps divided by the requests in the same window (")
                .append("steady".equals(d.get("window")) ? "load phase only" : "warm-up and load")
                .append("). Requests per run: A ").append(fmtList((List<Double>) alloc.get("requestsA")))
                .append(", B ").append(fmtList((List<Double>) alloc.get("requestsB"))).append(". All instances per request: A ")
                .append(fmt((double) alloc.get("totalA"), 1)).append(", B ").append(fmt((double) alloc.get("totalB"), 1))
                .append(". Watched classes first, then the ").append(rows.stream().filter(r -> !(boolean) r.get("watched")).count())
                .append(" largest changes of ").append(alloc.get("classesCompared")).append(" classes; arrays of any length are merged.\n\n");
        s.append("| Class | A | B | Δ | Δ % | Spread |\n| --- | ---: | ---: | ---: | ---: | --- |\n");
        for (var r : rows) {
            String name = "`" + r.get("class") + "`" + ((boolean) r.get("watched") ? " (watched)" : "");
            if (r.containsKey("missing")) {
                s.append("| ").append(name).append(" | 0 | 0 | | | not allocated |\n");
                continue;
            }
            s.append("| ").append(name).append(" | ")
                    .append(statCell((Map<String, Object>) r.get("a"), 3)).append(" | ")
                    .append(statCell((Map<String, Object>) r.get("b"), 3)).append(" | ")
                    .append(signed((double) r.get("delta"), 3)).append(" | ")
                    .append(r.get("deltaPct") != null ? signed((double) r.get("deltaPct"), 1) + "%"
                            : ((double) r.get("delta") == 0 ? "" : "new")).append(" | ")
                    .append(r.get("spread")).append(" |\n");
        }
        s.append('\n');
    }

    String bpf = (String) d.get("bpf");
    if (!bpf.isEmpty()) {
        s.append("## bpf allocation diff\n\n```text\n").append(bpf.stripTrailing()).append("\n```\n\n");
    }

    s.append("## Runs\n\n| Side | Run | Minutes | Requests | Throughput (req/s) | RSS after load (MiB) |\n| --- | --- | ---: | ---: | ---: | ---: |\n");
    for (var r : (List<Map<String, Object>>) d.get("runs")) {
        s.append("| ").append(r.get("side")).append(" | ").append(r.get("id")).append(" | ").append(r.get("durationMin"))
                .append(" | ").append(r.get("requests") == null ? "" : fmt((double) r.get("requests"), 0))
                .append(" | ").append(r.get("throughput") == null ? "" : fmt((double) r.get("throughput"), 1))
                .append(" | ").append(r.get("rssLoad") == null ? "" : fmt((double) r.get("rssLoad"), 1)).append(" |\n");
    }
    return s.toString();
}

@SuppressWarnings("unchecked")
String statCell(Map<String, Object> st, int digits) {
    String mean = fmt((double) st.get("mean"), digits);
    if ((int) st.get("n") < 2) {
        return mean;
    }
    return mean + " (" + fmt((double) st.get("min"), digits) + "–" + fmt((double) st.get("max"), digits) + ")";
}

String fmt(double v, int digits) {
    if (Double.isNaN(v)) {
        return "";
    }
    return String.format(Locale.ROOT, "%,." + digits + "f", v);
}

String signed(double v, int digits) {
    return (v > 0 ? "+" : "") + fmt(v, digits);
}

String fmtList(List<Double> values) {
    return String.join(", ", values.stream().map(v -> fmt(v, 0)).toList());
}

// ── HTML ─────────────────────────────────────────────────────────────────────

String html(Map<String, Object> data, Path template) throws IOException {
    String json = JqValues.fromJavaObject(data).toJsonString().replace("</", "<\\/");
    return Files.readString(template).replace("/*@DATA@*/null", json).replace("@TITLE@", escape((String) data.get("title")));
}

String escape(String s) {
    return s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;");
}
