// Test helper for run-benchmark-smoke.sh: writes two heap dumps of this JVM with a known number of
// java.lang.Integer allocations in between (run it with Epsilon GC so that nothing is freed).
//
// Usage: java -XX:+UnlockExperimentalVMOptions -XX:+UseEpsilonGC -Xmx512m tools/test/HeapDumps.java \
//            <start.hprof> <end.hprof> <integers>

import com.sun.management.HotSpotDiagnosticMXBean;
import java.lang.management.ManagementFactory;

static volatile Object sink;

void main(String[] args) throws IOException {
    var bean = ManagementFactory.getPlatformMXBean(HotSpotDiagnosticMXBean.class);
    bean.dumpHeap(args[0], false);
    int n = Integer.parseInt(args[2]);
    for (int i = 0; i < n; i++) {
        sink = Integer.valueOf(100_000 + i);
    }
    bean.dumpHeap(args[1], false);
}
