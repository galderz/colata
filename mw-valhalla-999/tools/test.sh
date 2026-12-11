#!/usr/bin/env bash
#
# test.sh: tests for the Java tools and the scripts, run by tools/check.sh (and so by make check and CI).
#
# Usage: tools/test.sh [<name>...]      names: inline-path probe-report class-versions manifest compare build
#                                              run-benchmark
#
# Golden tests compare a tool's output with tools/test/fixtures/<tool>/expected-*.txt. The expected files of the
# Java ports (InlinePath, ProbeReport) were produced by the original Python scripts before they were archived.
# build drives build.sh against fake checkouts (tools/test/build-smoke.sh). run-benchmark drives run-benchmark.sh
# and compare.sh end to end against a stub harness (tools/test/run-benchmark-smoke.sh); its Epsilon part runs only
# when jol-cli is available.

set -uo pipefail
# shellcheck source=common.sh
source "$(dirname "$0")/common.sh"
require_java25
cd "$MW_HOME" || exit 1

F="$MW_HOME/tools/test/fixtures"
JAVA="$JAVA_25_HOME/bin/java"
failed=0
ok()   { echo "ok    $*"; }
bad()  { echo "FAIL  $*"; failed=$((failed + 1)); }
SELECTED=("$@")
want() { [[ ${#SELECTED[@]} -eq 0 || " ${SELECTED[*]} " == *" $1 "* ]]; }
same() {   # same <name> <expected file> <command...>: the command's output must equal the file byte for byte
    local name="$1" expected="$2" actual
    shift 2
    actual="$(mktemp)"
    "$@" >"$actual" 2>&1
    if diff -u "$expected" "$actual" >"$actual.diff"; then
        ok "$name"
    else
        bad "$name"
        sed 's/^/      /' "$actual.diff" | head -40
    fi
    rm -f "$actual" "$actual.diff"
}

if want inline-path; then
    ip=(alloc-profiling/tools/InlinePath.java "$F/inline-path/logc-i.txt")
    same "inline-path: compile id"            "$F/inline-path/expected-1.txt" "$JAVA" "${ip[@]}" 9376 'Integer::valueOf'
    same "inline-path: regex, --children"     "$F/inline-path/expected-2.txt" "$JAVA" "${ip[@]}" 'FruitResource::list' 'Long::valueOf' --children
    same "inline-path: --children=2"          "$F/inline-path/expected-3.txt" "$JAVA" "${ip[@]}" 'Fruit' 'valueOf' --children=2
    same "inline-path: address, --log"        "$F/inline-path/expected-4.txt" "$JAVA" "${ip[@]}" 0x7f0000004100 'valueOf' --log "$F/inline-path/compilation.log"
    same "inline-path: no match"              "$F/inline-path/expected-5.txt" "$JAVA" "${ip[@]}" 'Fruit' 'NoSuchCallee'
fi

if want probe-report; then
    pr=(alloc-profiling/alloc-exp/probe/ProbeReport.java "$F/probe-report/raw.txt")
    same "probe-report: with perf map"        "$F/probe-report/expected-1.txt" "$JAVA" "${pr[@]}" "$F/probe-report/perf.map"
    same "probe-report: without perf map"     "$F/probe-report/expected-2.txt" "$JAVA" "${pr[@]}"
fi

if want class-versions; then
    t="$(mktemp -d)"
    mkdir -p "$t/src"
    printf 'public class P { static boolean m(Object o) { return o instanceof int i && i > 0; } }\n' > "$t/src/P.java"
    "$JAVA_25_HOME/bin/javac" --release 25 --enable-preview -d "$t/prev" "$t/src/P.java" 2>/dev/null
    printf 'public class Q { static int m(int i) { return i + 1; } }\n' > "$t/src/Q.java"
    "$JAVA_25_HOME/bin/javac" --release 21 -d "$t/plain" "$t/src/Q.java" 2>/dev/null
    "$JAVA_25_HOME/bin/jar" cf "$t/prev.jar" -C "$t/prev" .
    "$JAVA_25_HOME/bin/jar" cf "$t/plain.jar" -C "$t/plain" .
    out="$("$JAVA" tools/ClassVersions.java "$t/prev.jar" "$t/plain.jar")"
    if [[ "$out" == *"prev.jar classes=1 preview=1 versions=69.65535:1"* && "$out" == *"plain.jar classes=1 preview=0 versions=65.0:1"* ]]; then
        ok "class-versions: preview and plain class files"
    else
        bad "class-versions: unexpected output: $out"
    fi
    rm -rf "$t"
fi

if want manifest; then
    t="$(mktemp -d)"
    java_tool tools/Manifest.java "$t/a.json" name=x git.sha=abc n:=3 ok:=true
    java_tool tools/Manifest.java "$t/b.json" run=r1 build=@"$t/a.json"
    got="$(java_tool tools/Jq.java '[.run, .build.name, .build.git.sha, .build.n, .build.ok] | map(tostring) | join(",")' "$t/b.json")"
    [[ "$got" == "r1,x,abc,3,true" ]] && ok "manifest + jq: nesting, JSON values, @file" || bad "manifest + jq: got '$got'"
    rm -rf "$t"
fi

if want compare; then
    t="$(mktemp -d)"
    R="$F/compare/runs"
    for kind in perf epsilon; do
        ./compare.sh --a "$R"/*-baseline-"$kind"-* --b "$R"/*-hib-vc-entitykey-"$kind"-* --out "$t/$kind" >/dev/null 2>&1 \
            || bad "compare: $kind failed"
        same "compare: $kind Markdown" "$F/compare/expected-$kind.md" sed '/^Generated /d' "$t/$kind/compare.md"
        if grep -q '"title":"baseline vs hib-vc-entitykey"' "$t/$kind/compare.html" && ! grep -q '/\*@DATA@\*/' "$t/$kind/compare.html"; then
            ok "compare: $kind HTML has the data"
        else
            bad "compare: $kind HTML"
        fi
    done
    rm -rf "$t"
fi

if want build; then
    "$MW_HOME/tools/test/build-smoke.sh" && ok "build: fake checkouts, worktrees, module lists" || bad "build: fake checkouts, worktrees, module lists"
fi

if want run-benchmark; then
    "$MW_HOME/tools/test/run-benchmark-smoke.sh" && ok "run-benchmark: stub harness end to end" || bad "run-benchmark: stub harness end to end"
fi

if (( failed > 0 )); then
    echo "test.sh: $failed test(s) failed"
    exit 1
fi
echo "test.sh: all tests passed"
