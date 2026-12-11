#!/usr/bin/env bash
#
# build-smoke.sh: build.sh's orchestration against fake Hibernate, Quarkus and quickstart checkouts whose
# gradlew/mvnw only record their arguments and "publish" what the real ones would. Covers --check, variant
# validation, worktrees (created from committed state, reset on rebuild, refusing changes made by hand), the
# version and marker patches, the Quarkus module lists with and without preview, and that the user's own
# checkouts are never touched. The verify step needs a real Quarkus build and is not covered here.
# Run by tools/test.sh; exits non-zero on the first failed expectation.

set -euo pipefail
# shellcheck source=../common.sh
source "$(dirname "$0")/../common.sh"
cd "$MW_HOME" || exit 1

T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
fail() { echo "build-smoke: FAIL: $*" >&2; [[ -f "$T/out.log" ]] && tail -20 "$T/out.log" >&2; exit 1; }
commit() { git -C "$1" add -A && git -C "$1" -c user.name=t -c user.email=t@localhost commit -qm "$2"; }

export SRC="$T/src" WORKTREES="$T/wt" M2_REPO="$T/m2" VARIANTS_DIR="$T/vars" TARGET_DIR="$T/target"
export JAVA_28_HOME="$JAVA_25_HOME" MW_NO_HOOK=1 HIBERNATE_REPO="$T/src/hibernate-orm" QUARKUS_REPO="$T/src/quarkus"
export QUICKSTART_REPO="$T/src/quarkus-quickstarts" FAKE_LOG="$T/tools.log"
mkdir -p "$M2_REPO" "$VARIANTS_DIR" "$QUICKSTART_REPO/hibernate-orm-quickstart"
git -C "$QUICKSTART_REPO" init -q

# fake Hibernate: version files, Version.java, a gradlew that publishes an empty artifact folder
H="$HIBERNATE_REPO"
mkdir -p "$H/gradle" "$H/hibernate-core/src/main/java/org/hibernate"
echo "hibernateVersion=8.0.0.CR1" > "$H/gradle/version.properties"
echo "orm.jdk.max=25" > "$H/gradle.properties"
printf 'public final class Version {\n  public static String getVersionString() {\n    return VERSION;\n  }\n}\n' \
    > "$H/hibernate-core/src/main/java/org/hibernate/Version.java"
cat > "$H/gradlew" <<'EOF'
#!/usr/bin/env bash
echo "gradlew $*" >> "$FAKE_LOG"
repo="" ; for a in "$@"; do [[ "$a" == -Dmaven.repo.local=* ]] && repo="${a#*=}"; done
[[ " $* " == *" publishToMavenLocal "* ]] || exit 0
v="$(sed -n 's/^hibernateVersion=//p' gradle/version.properties)"
mkdir -p "$repo/org/hibernate/orm/hibernate-core/$v"
EOF
chmod +x "$H/gradlew"
git -C "$H" init -q
commit "$H" "8.0.0.CR1"
git -C "$H" tag 8.0.0.CR1
git -C "$H" checkout -q -b topic.vc
echo "// value class change" >> "$H/hibernate-core/src/main/java/org/hibernate/Version.java"
commit "$H" "value class change"
git -C "$H" checkout -q -
change_sha="$(git -C "$H" rev-parse topic.vc)"

# fake Quarkus: pom.xml with hibernate-orm.version, an mvnw that installs the BOM when it builds devtools/maven
Q="$QUARKUS_REPO"
mkdir -p "$Q"
printf '<project>\n  <properties>\n    <hibernate-orm.version>8.0.0.CR1</hibernate-orm.version>\n  </properties>\n</project>\n' > "$Q/pom.xml"
cat > "$Q/mvnw" <<'EOF'
#!/usr/bin/env bash
echo "mvnw JAVA_HOME=$JAVA_HOME MAVEN_OPTS=$MAVEN_OPTS $*" >> "$FAKE_LOG"
repo="" ; for a in "$@"; do [[ "$a" == -Dmaven.repo.local=* ]] && repo="${a#*=}"; done
if [[ " $* " == *" -pl devtools/maven "* ]]; then
    v="$(sed -n 's:.*<hibernate-orm.version>\(.*\)</hibernate-orm.version>.*:\1:p' pom.xml)"
    mkdir -p "$repo/io/quarkus/quarkus-bom/999-SNAPSHOT"
    echo "<version>$v</version>" > "$repo/io/quarkus/quarkus-bom/999-SNAPSHOT/quarkus-bom-999-SNAPSHOT.pom"
fi
EOF
chmod +x "$Q/mvnw"
git -C "$Q" init -q
commit "$Q" quarkus

variant() {   # variant <name> <HIBERNATE_REF> <LIB_PREVIEW> <RUN_PREVIEW>
    printf 'HIBERNATE_REF=%s\nQUARKUS_REF=HEAD\nLIB_PREVIEW=%s\nAPP_PREVIEW=%s\nRUN_PREVIEW=%s\nVALUE_CLASSES=\nIDENTITY_CLASSES=\nWATCH_CLASSES=\n' \
        "$2" "$3" "$3" "$4" > "$VARIANTS_DIR/$1.env"
}
variant plain "" false false
variant change topic.vc false false
variant prev "" true true
variant broken "" true false

hib_head="$(git -C "$H" rev-parse HEAD)"
q_head="$(git -C "$Q" rev-parse HEAD)"

# 1. --check and variant validation
./build.sh --variant plain --check >"$T/out.log" 2>&1 || fail "--check"
grep -q "Hibernate built as: 8.0.0.CR1-plain" "$T/out.log" || fail "--check did not print the version"
! ./build.sh --variant broken --check >"$T/out.log" 2>&1 || fail "an invalid variant was accepted"
grep -q "LIB_PREVIEW=true requires" "$T/out.log" || fail "no explanation for the invalid variant"

# 2. Hibernate and Quarkus for a variant without preview
./build.sh --variant plain --steps hibernate,quarkus >"$T/out.log" 2>&1 || fail "build plain"
wt="$WORKTREES/hibernate-orm/plain"
[[ "$(git -C "$wt" rev-parse HEAD)" == "$(git -C "$H" rev-parse 8.0.0.CR1)" ]] || fail "worktree not at the tag"
grep -qx "hibernateVersion=8.0.0.CR1-plain" "$wt/gradle/version.properties" || fail "version not patched"
grep -q 'MW-VALHALLA-plain' "$wt/hibernate-core/src/main/java/org/hibernate/Version.java" || fail "marker not injected"
[[ -d "$M2_REPO/org/hibernate/orm/hibernate-core/8.0.0.CR1-plain" ]] || fail "hibernate-core not published"
grep -q "8.0.0.CR1-plain" "$M2_REPO/io/quarkus/quarkus-bom/999-SNAPSHOT/quarkus-bom-999-SNAPSHOT.pom" || fail "BOM not built"
grep -q "gradlew .*-Dmaven.repo.local=$M2_REPO" "$FAKE_LOG" || fail "Gradle did not get the Maven repository"
grep -q -- "-pl !extensions/hibernate-orm/runtime" "$FAKE_LOG" || fail "phase 1 does not exclude the Hibernate modules"
! grep -q -- "-pl !extensions/data/processor" "$FAKE_LOG" || fail "data/processor excluded without preview"
! grep -q "enablePreview" "$FAKE_LOG" || fail "preview flags without LIB_PREVIEW"
[[ "$(grep -c "install -f extensions/panache/panache-hibernate-common" "$FAKE_LOG")" == 1 ]] || fail "phase 2 module built more than once"
grep -q "JAVA_HOME=$JAVA_25_HOME MAVEN_OPTS=-Xmx4g install -Dquickly -pl devtools/maven" "$FAKE_LOG" || fail "phase 3 not on JDK 25"
[[ -z "$(git -C "$H" status --porcelain)" && "$(git -C "$H" rev-parse HEAD)" == "$hib_head" ]] || fail "the Hibernate checkout was touched"
[[ -z "$(git -C "$Q" status --porcelain)" && "$(git -C "$Q" rev-parse HEAD)" == "$q_head" ]] || fail "the Quarkus checkout was touched"

# 3. a change variant builds its own branch, committed state only, in its own worktree
echo "uncommitted" >> "$H/gradle.properties"
./build.sh --variant change --steps hibernate >"$T/out.log" 2>&1 || fail "build change"
[[ "$(git -C "$WORKTREES/hibernate-orm/change" rev-parse HEAD)" == "$change_sha" ]] || fail "change worktree not at topic.vc"
! grep -q uncommitted "$WORKTREES/hibernate-orm/change/gradle.properties" || fail "uncommitted changes leaked into the build"
grep -q uncommitted "$H/gradle.properties" || fail "the user's uncommitted change was lost"
git -C "$H" checkout -q -- gradle.properties

# 4. rebuilding resets build.sh's own patches; a change made by hand in a worktree stops the build
./build.sh --variant plain --steps hibernate >"$T/out.log" 2>&1 || fail "rebuild plain"
echo "edited by hand" >> "$wt/hibernate-core/src/main/java/org/hibernate/Version.java"
echo "hand" > "$wt/HAND.txt" && git -C "$wt" add HAND.txt
! ./build.sh --variant plain --steps hibernate >"$T/out.log" 2>&1 || fail "a hand-made change was overwritten"
grep -q "did not make" "$T/out.log" || fail "no explanation for the refused worktree"

# 5. preview: data/processor moves to phase 2, preview flags and --enable-preview for Maven
: > "$FAKE_LOG"
./build.sh --variant prev --steps quarkus >"$T/out.log" 2>&1 || fail "build prev quarkus"
grep -q -- "-pl !extensions/data/processor" "$FAKE_LOG" || fail "data/processor not excluded from phase 1 with preview"
grep -q "MAVEN_OPTS=-Xmx4g --enable-preview install -f extensions/data/processor -DskipTests -Dformat.skip=true -Dforbiddenapis.skip=true -Dmaven.compiler.enablePreview=true -Dmaven.compiler.release=28" "$FAKE_LOG" \
    || fail "phase 2 lacks the preview flags"
grep -q "8.0.0.CR1-prev" "$M2_REPO/io/quarkus/quarkus-bom/999-SNAPSHOT/quarkus-bom-999-SNAPSHOT.pom" || fail "BOM not rebuilt for prev"
echo "build-smoke: ok"
