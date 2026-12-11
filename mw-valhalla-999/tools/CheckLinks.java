// Checks that relative links in Markdown files point to files or folders that exist.
// Skips archive-* folders (frozen) and target/. External links (http, https, mailto) and anchors are not checked.
//
// Usage: java tools/CheckLinks.java <folder>
// Prints one line per broken link and exits 1 if there is any.

import java.util.regex.Pattern;

void main(String[] args) throws IOException {
    Path root = Path.of(args.length > 0 ? args[0] : ".").toAbsolutePath().normalize();
    Pattern link = Pattern.compile("\\]\\(([^)\\s]+)(?:\\s+\"[^\"]*\")?\\)");
    List<String> broken = new ArrayList<>();
    try (var paths = Files.walk(root)) {
        for (Path md : paths.filter(p -> p.toString().endsWith(".md")).toList()) {
            Path rel = root.relativize(md);
            String first = rel.getName(0).toString();
            if (first.startsWith("archive-") || first.equals("target")) {
                continue;
            }
            boolean inFence = false;
            List<String> lines = Files.readAllLines(md);
            for (int i = 0; i < lines.size(); i++) {
                String line = lines.get(i);
                if (line.strip().startsWith("```")) {
                    inFence = !inFence;
                    continue;
                }
                if (inFence) {
                    continue;
                }
                var m = link.matcher(line);
                while (m.find()) {
                    String target = m.group(1);
                    if (target.matches("^[a-zA-Z][a-zA-Z0-9+.-]*:.*") || target.startsWith("#")) {
                        continue;
                    }
                    String file = target.replaceAll("#.*$", "");
                    if (file.isEmpty()) {
                        continue;
                    }
                    Path resolved = md.getParent().resolve(file).normalize();
                    if (!Files.exists(resolved)) {
                        broken.add(rel + ":" + (i + 1) + ": " + target);
                    }
                }
            }
        }
    }
    broken.forEach(System.out::println);
    if (!broken.isEmpty()) {
        System.exit(1);
    }
}
