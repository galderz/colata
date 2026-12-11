// Runs a jq expression on a JSON file with jjq, so shell scripts never parse JSON themselves.
// Prints each result on its own line: strings raw (like jq -r), everything else as JSON.
//
// Usage: java -cp "$(tools/jjq.sh)" tools/Jq.java '<jq expression>' <file.json>
// Example: java -cp "$(tools/jjq.sh)" tools/Jq.java '.hibernate.version' target/builds/baseline.json

import io.hyperfoil.tools.jjq.JqProgram;
import io.hyperfoil.tools.jjq.value.JqValue;
import io.hyperfoil.tools.jjq.value.JqValues;

void main(String[] args) throws IOException {
    if (args.length != 2) {
        System.err.println("usage: Jq.java '<jq expression>' <file.json>");
        System.exit(2);
    }
    JqValue input = JqValues.parse(Files.readString(Path.of(args[1])));
    for (JqValue result : JqProgram.compile(args[0]).applyAll(input)) {
        System.out.println(result.isString() ? result.stringValue() : result.toJsonString());
    }
}
