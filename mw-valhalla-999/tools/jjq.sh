#!/usr/bin/env bash
#
# Prints the class path entry for jjq (io.hyperfoil.tools:jjq-core), the JSON library the Java tools use.
# Downloads the pinned version into the Maven local repository on first use.
#
# Usage: tools/jjq.sh            prints the path of jjq-core-<version>.jar
# Override: JJQ_JAR=/path/to/jjq-core.jar (e.g. built from a jjq checkout)

set -euo pipefail
# shellcheck source=common.sh
source "$(dirname "$0")/common.sh"

if [[ -n "${JJQ_JAR:-}" ]]; then
    [[ -f "$JJQ_JAR" ]] || die "JJQ_JAR=$JJQ_JAR does not exist"
    echo "$JJQ_JAR"
    exit 0
fi

jar="$HOME/.m2/repository/io/hyperfoil/tools/jjq-core/$JJQ_VERSION/jjq-core-$JJQ_VERSION.jar"
if [[ ! -f "$jar" ]]; then
    require_cmd mvn
    echo "tools/jjq.sh: downloading io.hyperfoil.tools:jjq-core:$JJQ_VERSION" >&2
    mvn -q dependency:get -Dartifact="io.hyperfoil.tools:jjq-core:$JJQ_VERSION" -Dtransitive=false >&2 \
        || die "could not download jjq-core $JJQ_VERSION; build it from https://github.com/Hyperfoil/jjq (tag $JJQ_VERSION) and set JJQ_JAR"
fi
echo "$jar"
