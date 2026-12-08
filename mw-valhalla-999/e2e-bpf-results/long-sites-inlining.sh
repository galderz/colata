#!/usr/bin/env bash
# regenerates e2e-bpf-results/long-sites-inlining.txt; run from ~/e2e-runs
P=~/src/colata/mw-valhalla-999/inline-path.py
run() { echo "\$ inline-path.py $*"; python3 $P "$@"; }
echo "# C2 inlining at the java.lang.Long allocation sites (quarkus3-jvm, --enable-preview, app built with value classes)"
echo "# logc-i.txt = java -jar logc.jar -i <LogCompilation log> (jdk/src/utils/LogCompilation, mvn package)."
echo "# Each block shows the exact inline-path.py command. Selector choice:"
echo "#  - bpf-2: the selector is a return pc recorded by bpf (@c2_site in the .raw, also in the .scopes file);"
echo "#    --log finds the compile(s) whose nmethod range contains it. All 5 pcs below map to exactly one compile."
echo "#  - async-profiler runs: no pc in the profile, only the compilation unit's method and tier, so the"
echo "#    selector is a method regex matching all compiles of that method; the matching level-4 compile(s)"
echo "#    are candidates (one per site in ap-2; two for executeInContext in ap-1, see the end)."
echo "#  - '-> <id> make_not_entrant: <reason>' = that code was invalidated later."
echo
echo "########## bpf-2 run (bpf + SA scopes + LogCompilation), 209,329 requests"
echo "# Long C2 site, 388,529x. SA: SqlClientAttributesExtractor.onStart@885:187 > ServerAttributesExtractor.onStart@6:47 >"
echo "#   InternalServerAttributesExtractor.onStart@64:33 > UnsafeAttributes.put@7:69 > HashMap.put@9:644 > HashMap.putVal@29:662"
run bpf-2/logc-i.txt 0x7f093c2f3550 'InternalServerAttributesExtractor::onStart' --children=4 --log bpf-2/compilation-pid26577.log \
  | grep -v "type profile" | grep -E "^[#$]|^9376|@ 885 |@ 6 io|@ 61 |@ 64 |@ 7 java.util.HashMap::put|@ 9 java.util.HashMap::putVal|@ (20|56|152|288) java.util.HashMap|->" \
  | awk '/^9376/{h=1} /@ 61 /{p=1} !h||p||/^9376|@ 885|@ 6 io/'
echo "#   (the --children output is filtered here to the put at bci 64; full: drop the grep/awk)"
echo
echo "# Long C2 site, 172,613x. SA: AdditionalServerAttributesExtractor.onEnd@42:336 > UnsafeAttributes.put@7:69 > HashMap.put@9:644 > HashMap.putVal@29:662"
run bpf-2/logc-i.txt 0x7f093c4358c4 'getContentLength|Long::valueOf|UnsafeAttributes::put|HashMap::(put|putVal|resize|newNode)' --log bpf-2/compilation-pid26577.log
echo "# Long C2 site, 134,077x. SA: HttpServerAttributesExtractor.onEnd@8:95 > HttpCommonAttributesExtractor.onEnd@50:96 > UnsafeAttributes.put@7:69 > HashMap.put@9:644 > HashMap.putVal@19:661"
run bpf-2/logc-i.txt 0x7f093c439f38 'Long::valueOf|UnsafeAttributes::put|HashMap::(put|putVal|resize)' --log bpf-2/compilation-pid26577.log | awk '/@ 156 /{exit} 1'
echo
echo "# Long C2 sites, 130,586x and 38,899x. SA: VertxHttpServerMetrics\$\$Lambda.apply@14 (areturn: the Long is returned as Object)."
echo "# apply was compiled 4 times (tier 2, 4, 3, 4): C2 compile 11370 hit an uncommon trap, was made not entrant, the"
echo "# method went back to tier 3 and was recompiled by C2 as 13268. Both C2 versions allocated during the run (two pcs):"
run bpf-2/logc-i.txt 0x7f093c418d14 'Sample::stop|Long::valueOf' --log bpf-2/compilation-pid26577.log
run bpf-2/logc-i.txt 0x7f093c7594c8 'Sample::stop|Long::valueOf' --log bpf-2/compilation-pid26577.log
echo "# all compiles of apply (what a method regex selects):"
run bpf-2/logc-i.txt 'VertxHttpServerMetrics\$\$Lambda.*::apply' 'Sample::stop|Long::valueOf'
echo "# why apply is not inlined into its callers (all compiles of responseComplete / responseEnd that reach it):"
run bpf-2/logc-i.txt 'responseComplete|VertxHttpServerMetrics::responseEnd ' 'executeInContext|VertxHttpServerMetrics\$\$Lambda.*::apply'
echo "########## ap-1 run (async-profiler cstack=vmx + LogCompilation), 40,359 requests"
echo "# compilation unit in the profile: NoopOpenTelemetryExemplarContextUnwrapper.executeInContext [C2], apply inlined."
echo "# Two C2 compiles of executeInContext exist (13163, made not entrant at 132.9 s, and 13838 after it); the profile"
echo "# cannot tell which one allocated (both inline apply the same way):"
run ap-1/logc-i.txt 'NoopOpenTelemetryExemplarContextUnwrapper::executeInContext' 'Lambda.*::apply|Sample::stop|Long::valueOf'
echo "# why executeInContext is not inlined into responseComplete (the compile containing responseEnd):"
run ap-1/logc-i.txt 13099 'OpenTelemetryContextUnwrapper::executeInContext|NoopOpenTelemetryExemplarContextUnwrapper::executeInContext'
echo "########## ap-2 run, 43,104 requests: same sites, same shapes (one level-4 compile per method)"
run ap-2/logc-i.txt '^\d+ +4 .*InternalServerAttributesExtractor::onStart' 'Long::valueOf|UnsafeAttributes::put|HashMap::(put|putVal|resize)'
run ap-2/logc-i.txt '^\d+ +4 .*NoopOpenTelemetryExemplarContextUnwrapper::executeInContext' 'Lambda.*::apply|Sample::stop|Long::valueOf'
