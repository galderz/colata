#!/usr/bin/env bash
#
# heapdump-stats.sh: per-class instance counts of a heap dump, with OpenJDK JOL (`jol-cli heapdump-stats`).
# run-benchmark.sh --mode epsilon calls it for every dump; run it by hand on any .hprof.
#
# Usage: alloc-profiling/heapdump-stats.sh <file.hprof> [<out.txt>]     (default out: <file>.heapdump-stats.txt)
#
# Prints every class (JOL prints only 30 per table by default). INSTANCES are exact; SIZE and SUM SIZE are JOL's
# layout simulation for the JDK that runs JOL (JAVA_25_HOME), not the snapshot JDK. compare.sh reads the first
# table. Downloads the pinned jol-cli (JOL_VERSION) on first use; override with JOL_JAR=<jol-cli-full.jar>.
# JOL_HEAP sets JOL's own heap (default -Xmx8g).

set -euo pipefail
# shellcheck source=../tools/common.sh
source "$(dirname "$0")/../tools/common.sh"

[[ "${1:-}" == --help || $# -lt 1 ]] && { sed -n '2,/^$/{ s/^# \{0,1\}//; p }' "$0"; exit 0; }
hprof="$1"
out="${2:-${hprof%.hprof}.heapdump-stats.txt}"
[[ -f "$hprof" ]] || die "no heap dump $hprof"
require_java25

jar="${JOL_JAR:-$HOME/.m2/repository/org/openjdk/jol/jol-cli/$JOL_VERSION/jol-cli-$JOL_VERSION-full.jar}"
if [[ ! -f "$jar" ]]; then
    require_cmd mvn
    echo "heapdump-stats.sh: downloading org.openjdk.jol:jol-cli:$JOL_VERSION:jar:full" >&2
    mvn -q dependency:get -Dartifact="org.openjdk.jol:jol-cli:$JOL_VERSION:jar:full" -Dtransitive=false >&2 \
        || die "could not download jol-cli $JOL_VERSION; set JOL_JAR"
fi

"$JAVA_25_HOME/bin/java" ${JOL_HEAP:--Xmx8g} -DprintFirst=100000000 -jar "$jar" heapdump-stats "$hprof" > "$out" 2> "$out.log" \
    || { cat "$out.log" >&2; die "jol-cli heapdump-stats failed for $hprof"; }
grep -q '=== Class Histogram' "$out" || die "no class histogram in $out"
rm -f "$out.log"
echo "heapdump-stats: $out"
