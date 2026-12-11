// Writes a JSON manifest (build or run record) from key=value arguments and existing JSON files.
//
// Usage: java -cp "$(tools/jjq.sh)" tools/Manifest.java <out.json> <entry>...
//   key=value        a string
//   key:=<json>      a JSON value, e.g. requests:=1234 or ok:=true
//   key=@<file>      the parsed content of a JSON file
// Dotted keys nest: git.quarkus=abc writes {"git": {"quarkus": "abc"}}. Later entries replace earlier ones.

import io.hyperfoil.tools.jjq.value.JqValues;

void main(String[] args) throws IOException {
    if (args.length < 1) {
        System.err.println("usage: Manifest.java <out.json> [key=value | key:=<json> | key=@<file>]...");
        System.exit(2);
    }
    Map<String, Object> root = new LinkedHashMap<>();
    for (int i = 1; i < args.length; i++) {
        String arg = args[i];
        int eq = arg.indexOf('=');
        if (eq <= 0) {
            throw new IllegalArgumentException("expected key=value, got: " + arg);
        }
        boolean json = arg.charAt(eq - 1) == ':';
        String key = arg.substring(0, json ? eq - 1 : eq);
        String raw = arg.substring(eq + 1);
        Object value;
        if (json) {
            value = JqValues.parse(raw).toJavaObject();
        } else if (raw.startsWith("@")) {
            value = JqValues.parse(Files.readString(Path.of(raw.substring(1)))).toJavaObject();
        } else {
            value = raw;
        }
        put(root, key, value);
    }
    Files.writeString(Path.of(args[0]), JqValues.toPrettyJsonString(JqValues.fromJavaObject(root)) + "\n");
}

@SuppressWarnings("unchecked")
void put(Map<String, Object> root, String key, Object value) {
    String[] parts = key.split("\\.");
    Map<String, Object> node = root;
    for (int i = 0; i < parts.length - 1; i++) {
        Object child = node.get(parts[i]);
        if (!(child instanceof Map)) {
            child = new LinkedHashMap<String, Object>();
            node.put(parts[i], child);
        }
        node = (Map<String, Object>) child;
    }
    node.put(parts[parts.length - 1], value);
}
