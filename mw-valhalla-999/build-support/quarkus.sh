# shellcheck shell=bash
# build_quarkus: the Quarkus modules the benchmark needs, against the variant's Hibernate version.
# Sourced by build.sh, which sets QUARKUS_SHA, CUSTOM_VERSION, LIB_PREVIEW, CLEAN.
#
# Merges the pre-reorg build-with-preview.sh and build-no-preview.sh. With LIB_PREVIEW=true, every module that
# compiles against hibernate-core (directly or through quarkus-hibernate-orm) is compiled with JDK 28 and
# --enable-preview, because preview class files can only be read by preview-enabled code.
#
#   phase 1  dependencies of the Hibernate modules plus the other extensions the benchmark app uses,
#            without the Hibernate modules themselves (JDK 28, no preview)
#   phase 2  the Hibernate modules, in dependency order (JDK 28, preview flags when LIB_PREVIEW=true)
#   phase 3  quarkus-maven-plugin with JDK 25 (sisu-maven-plugin cannot parse JDK 28 class files)

QUARKUS_PATCHED_FILES=(pom.xml)

# Modules that compile against hibernate-core / quarkus-hibernate-orm: excluded from phase 1, built in phase 2
QUARKUS_HIBERNATE_MODULES=(
    extensions/hibernate-orm/runtime
    extensions/hibernate-orm/runtime-dev
    extensions/hibernate-orm/deployment-spi
    extensions/hibernate-orm/deployment
    extensions/panache/panache-hibernate-common/runtime
    extensions/panache/panache-hibernate-common/deployment
    extensions/panache/hibernate-orm-panache-common/runtime
    extensions/panache/hibernate-orm-panache-common/deployment
    extensions/panache/hibernate-orm-panache/runtime
    extensions/panache/hibernate-orm-panache/deployment
)

# Other extensions the spring-quarkus-perf-comparison app and the quickstart need
QUARKUS_OTHER_MODULES=(
    extensions/resteasy-reactive/rest-jackson/deployment
    extensions/hibernate-validator/deployment
    extensions/smallrye-health/deployment
    extensions/config-yaml/deployment
    extensions/micrometer-opentelemetry/deployment
    extensions/jdbc/jdbc-postgresql/deployment
    extensions/container-image/container-image-jib/deployment
    extensions/observability-devservices/sink/lgtm
    extensions/observability-devservices/deployment
    test-framework/junit-mockito
    devtools/maven
)

build_quarkus() {
    local wt="$WORKTREES/quarkus/shared"
    info "quarkus: $QUARKUS_SHA with hibernate-orm.version=$CUSTOM_VERSION in $wt"
    ensure_worktree "$QUARKUS_REPO" "$wt" "$QUARKUS_SHA" "${QUARKUS_PATCHED_FILES[@]}"

    # ASM in the Maven/Quarkus plugins cannot read JDK 28 class files (issue 7); idempotent. Run for every
    # variant: the benchmark app is built on the snapshot JDK even without preview.
    M2_REPO="$M2_REPO" "$MW_HOME/build-support/patches/patch-asm-classreader.sh"

    (
        cd "$wt" || exit 1
        sed -i "s|<hibernate-orm.version>[^<]*</hibernate-orm.version>|<hibernate-orm.version>${CUSTOM_VERSION}</hibernate-orm.version>|" pom.xml
        grep -q "<hibernate-orm.version>${CUSTOM_VERSION}<" pom.xml || die "could not set hibernate-orm.version in $wt/pom.xml"

        local maven_opts="-Xmx4g"
        local repo=(-Dmaven.repo.local="$M2_REPO")
        local lib_flags=(-Dformat.skip=true -Dforbiddenapis.skip=true)
        local lib_maven_opts="$maven_opts"
        if [[ "$LIB_PREVIEW" == true ]]; then
            lib_flags+=(-Dmaven.compiler.enablePreview=true -Dmaven.compiler.release=28)
            # the Maven JVM itself loads preview classes (hibernate-processor, deployment classes)
            lib_maven_opts="$maven_opts --enable-preview"
        fi
        local clean=()
        [[ "$CLEAN" == true ]] && clean=(clean)

        local m pl=()
        for m in "${QUARKUS_HIBERNATE_MODULES[@]}" "${QUARKUS_OTHER_MODULES[@]}"; do pl+=(-pl "$m"); done
        pl+=(-pl '!devtools/maven')
        # with preview, data/processor compiles against Hibernate and moves to phase 2
        [[ "$LIB_PREVIEW" == true ]] && pl+=(-pl '!extensions/data/processor')
        for m in "${QUARKUS_HIBERNATE_MODULES[@]}"; do pl+=(-pl "!$m"); done

        info "quarkus phase 1: dependencies and other extensions (JDK 28, no preview)"
        MAVEN_OPTS="$maven_opts" JAVA_HOME="$JAVA_28_HOME" ./mvnw "${clean[@]}" install -Dquickly -am "${pl[@]}" "${repo[@]}"

        local phase2=(extensions/panache/panache-hibernate-common extensions/hibernate-orm
                      extensions/panache/hibernate-orm-panache-common)
        [[ "$LIB_PREVIEW" == true ]] && phase2+=(extensions/data/processor)
        phase2+=(extensions/panache/hibernate-orm-panache)
        for m in "${phase2[@]}"; do
            info "quarkus phase 2: $m (JDK 28, preview=$LIB_PREVIEW)"
            MAVEN_OPTS="$lib_maven_opts" JAVA_HOME="$JAVA_28_HOME" ./mvnw "${clean[@]}" install -f "$m" -DskipTests \
                "${lib_flags[@]}" "${repo[@]}"
        done

        info "quarkus phase 3: quarkus-maven-plugin (JDK 25)"
        MAVEN_OPTS="$maven_opts" JAVA_HOME="$JAVA_25_HOME" ./mvnw install -Dquickly -pl devtools/maven "${repo[@]}"
    )

    local bom="$M2_REPO/io/quarkus/quarkus-bom/999-SNAPSHOT/quarkus-bom-999-SNAPSHOT.pom"
    grep -q "$CUSTOM_VERSION" "$bom" 2>/dev/null || die "the Quarkus BOM in $M2_REPO does not reference $CUSTOM_VERSION"
    info "quarkus: 999-SNAPSHOT installed with hibernate-orm.version=$CUSTOM_VERSION"
}
