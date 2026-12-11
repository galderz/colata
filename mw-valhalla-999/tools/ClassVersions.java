// Counts class-file versions in jars, to check whether a library was compiled with --enable-preview:
// javac marks a class file as preview-dependent by setting its minor version to 65535.
//
// Usage: java tools/ClassVersions.java <jar>...
// Output, one line per jar:
//   <jar> classes=<n> preview=<n> versions=<major>.<minor>:<count>,...

import java.util.zip.ZipFile;

void main(String[] args) throws IOException {
    if (args.length == 0) {
        System.err.println("usage: ClassVersions.java <jar>...");
        System.exit(2);
    }
    for (String jar : args) {
        Map<String, Integer> versions = new TreeMap<>();
        int classes = 0;
        int preview = 0;
        try (ZipFile zip = new ZipFile(jar)) {
            var entries = zip.entries();
            while (entries.hasMoreElements()) {
                var entry = entries.nextElement();
                if (entry.isDirectory() || !entry.getName().endsWith(".class")) {
                    continue;
                }
                byte[] header;
                try (var in = zip.getInputStream(entry)) {
                    header = in.readNBytes(8);
                }
                if (header.length < 8 || (header[0] & 0xff) != 0xca || (header[1] & 0xff) != 0xfe) {
                    continue;
                }
                int minor = ((header[4] & 0xff) << 8) | (header[5] & 0xff);
                int major = ((header[6] & 0xff) << 8) | (header[7] & 0xff);
                classes++;
                if (minor == 0xffff) {
                    preview++;
                }
                versions.merge(major + "." + minor, 1, Integer::sum);
            }
        }
        StringJoiner joined = new StringJoiner(",");
        versions.forEach((version, count) -> joined.add(version + ":" + count));
        System.out.println(jar + " classes=" + classes + " preview=" + preview + " versions=" + joined);
    }
}
