# shellcheck shell=bash
# build_hibernate: Hibernate ORM for the current variant, built in its own worktree.
# Sourced by build.sh, which sets VARIANT, HIBERNATE_SHA, CUSTOM_VERSION, MARKER, LIB_PREVIEW, CLEAN.
# Learnings behind each step: build-support/BUILD-LEARNINGS.md (issue numbers below).

HIBERNATE_PATCHED_FILES=(gradle/version.properties gradle.properties hibernate-core/src/main/java/org/hibernate/Version.java)

build_hibernate() {
    local wt="$WORKTREES/hibernate-orm/$VARIANT"
    info "hibernate: $CUSTOM_VERSION from $HIBERNATE_SHA in $wt"
    ensure_worktree "$HIBERNATE_REPO" "$wt" "$HIBERNATE_SHA" "${HIBERNATE_PATCHED_FILES[@]}"
    (
        cd "$wt" || exit 1
        sed -i "s|^hibernateVersion=.*|hibernateVersion=${CUSTOM_VERSION}|" gradle/version.properties
        # The marker goes into getVersionString(), not initVersion(): the version-injection Gradle plugin
        # rewrites initVersion() bytecode.
        sed -i 's|return VERSION;|return VERSION + " ['"$MARKER"']";|' hibernate-core/src/main/java/org/hibernate/Version.java
        grep -q "$MARKER" hibernate-core/src/main/java/org/hibernate/Version.java \
            || die "could not inject the marker into Version.java"

        local args=(-Dorg.gradle.java.home="$JAVA_25_HOME")
        if [[ "$LIB_PREVIEW" == true ]]; then
            sed -i "s|^orm.jdk.max=.*|orm.jdk.max=28|" gradle.properties
            cp "$MW_HOME/build-support/gradle/enable-preview.gradle" .
            HIBERNATE_DIR="$wt" "$MW_HOME/build-support/patches/download-bnd.sh"
            # Issue 1: bnd cannot parse Valhalla stack map frames; idempotent
            "$MW_HOME/build-support/patches/patch-bnd-stackmap.sh" "$JAVA_25_HOME"
            ./gradlew --stop >/dev/null 2>&1 || true
            args+=(--init-script enable-preview.gradle)
            args+=(-x spotlessApply -x spotlessCheck -x spotlessJava -x spotlessJavaApply -x spotlessJavaCheck)
        fi
        [[ "$CLEAN" == true ]] && args+=(clean)
        args+=(-Igradle/init.gradle publishToMavenLocal -x test -x javadoc --no-build-cache)
        args+=(-Dmaven.repo.local="$M2_REPO")
        ./gradlew "${args[@]}"
    )
    [[ -d "$M2_REPO/org/hibernate/orm/hibernate-core/$CUSTOM_VERSION" ]] \
        || die "hibernate-core $CUSTOM_VERSION was not published to $M2_REPO"
    info "hibernate: published $CUSTOM_VERSION"
}
