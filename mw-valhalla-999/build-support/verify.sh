# shellcheck shell=bash
# verify_build: prove that the variant's libraries are what the variant asked for. Every check fails the build.
# write_build_manifest: record what was built in target/builds/<variant>.json.
# Sourced by build.sh.
#
# The quickstart copy lives in target/verify-app/<variant>; real files from build-support/verify-app/ are laid
# over it (two REST endpoints, ValueClasses helper, H2 application.properties).

VERIFY_PORT="${VERIFY_PORT:-18080}"

verify_build() {
    local out="$TARGET_DIR/verify-app/$VARIANT"
    local log="$TARGET_DIR/verify-app/$VARIANT.log"
    info "verify: quickstart in $out"
    rm -rf "$out"
    mkdir -p "$(dirname "$out")"
    cp -r "$QUICKSTART_REPO/hibernate-orm-quickstart" "$out"
    (
        cd "$out" || exit 1
        # local Quarkus build, H2 instead of PostgreSQL, no legacy compiler settings, Jackson 3 packages
        sed -i 's|<quarkus.platform.group-id>io.quarkus.platform</quarkus.platform.group-id>|<quarkus.platform.group-id>io.quarkus</quarkus.platform.group-id>|' pom.xml
        sed -i 's|<quarkus.platform.version>[^<]*</quarkus.platform.version>|<quarkus.platform.version>999-SNAPSHOT</quarkus.platform.version>|' pom.xml
        sed -i 's|<artifactId>quarkus-jdbc-postgresql</artifactId>|<artifactId>quarkus-jdbc-h2</artifactId>|' pom.xml
        sed -i '/<source>11<\/source>/d; /<target>11<\/target>/d' pom.xml
        local fr=src/main/java/org/acme/hibernate/orm/FruitResource.java
        sed -i 's|import com.fasterxml.jackson.databind.ObjectMapper;|import tools.jackson.databind.json.JsonMapper;|' "$fr"
        sed -i 's|import com.fasterxml.jackson.databind.node.ObjectNode;|import tools.jackson.databind.node.ObjectNode;|' "$fr"
        sed -i 's|ObjectMapper objectMapper;|JsonMapper objectMapper;|' "$fr"
        cp -r "$MW_HOME/build-support/verify-app/." .

        local repo=(-Dmaven.repo.local="$M2_REPO")
        if [[ "$LIB_PREVIEW" == true || "$APP_PREVIEW" == true ]]; then
            # compiled against preview class files: the app needs --enable-preview and --release 28 too
            MAVEN_OPTS="-Xmx2g --enable-preview" JAVA_HOME="$JAVA_28_HOME" ./mvnw clean package \
                -Dmaven.compiler.enablePreview=true -Dmaven.compiler.release=28 -DargLine="--enable-preview" "${repo[@]}"
        else
            JAVA_HOME="$JAVA_25_HOME" ./mvnw clean package "${repo[@]}"
        fi

        info "verify 1/4: dependency tree"
        local dep
        dep="$(JAVA_HOME="$JAVA_25_HOME" ./mvnw dependency:tree "${repo[@]}" 2>/dev/null | grep "hibernate-core" || true)"
        echo "      $dep"
        [[ "$dep" == *"$CUSTOM_VERSION"* ]] || die "verify: the dependency tree does not show hibernate-core $CUSTOM_VERSION"
    )

    info "verify 2/4: class-file versions (preview class files have minor version 65535)"
    local core="$M2_REPO/org/hibernate/orm/hibernate-core/$CUSTOM_VERSION/hibernate-core-$CUSTOM_VERSION.jar"
    local qho="$M2_REPO/io/quarkus/quarkus-hibernate-orm/999-SNAPSHOT/quarkus-hibernate-orm-999-SNAPSHOT.jar"
    local jar line preview
    VERIFY_PREVIEW_COUNTS=()
    for jar in "$core" "$qho"; do
        [[ -f "$jar" ]] || die "verify: missing $jar"
        line="$(java_tool tools/ClassVersions.java "$jar")"
        echo "      $line"
        preview="${line##* preview=}"
        preview="${preview%% *}"
        VERIFY_PREVIEW_COUNTS+=("$(basename "$jar")=$preview")
        if [[ "$LIB_PREVIEW" == false && "$preview" != 0 ]]; then
            die "verify: $(basename "$jar") has $preview preview class files but LIB_PREVIEW=false (stale jars?)"
        fi
    done

    info "verify 3/4: runtime version marker"
    "$JAVA_28_HOME/bin/java" --enable-preview -Dquarkus.http.port="$VERIFY_PORT" \
        -jar "$out/target/quarkus-app/quarkus-run.jar" >"$log" 2>&1 &
    local app=$!
    # shellcheck disable=SC2064
    trap "kill $app 2>/dev/null || true" EXIT
    local url="http://localhost:$VERIFY_PORT" ready=false
    for _ in $(seq 1 60); do
        if curl -sf -o /dev/null "$url/hibernate-version"; then ready=true; break; fi
        kill -0 "$app" 2>/dev/null || break
        sleep 1
    done
    [[ "$ready" == true ]] || { cat "$log" >&2; die "verify: the quickstart did not start within 60 s (log: $log)"; }
    local version
    version="$(curl -sf "$url/hibernate-version")"
    echo "      GET /hibernate-version => $version"
    [[ "$version" == *"$MARKER"* ]] || die "verify: marker $MARKER missing from the runtime version"
    [[ "$version" == *"$CUSTOM_VERSION"* ]] || die "verify: version $CUSTOM_VERSION missing from the runtime version"

    info "verify 4/4: value and identity classes"
    # java.lang.Integer is a value class on the snapshot JDK with --enable-preview: if it is not, the runtime
    # cannot tell value from identity classes and the checks below would mean nothing
    local names="java.lang.Integer,${VALUE_CLASSES},${IDENTITY_CLASSES}" answer name
    answer="$(curl -sf "$url/value-classes?names=${names}")"
    echo "$answer" | sed 's/^/      /'
    grep -qx "java.lang.Integer=true" <<<"$answer" \
        || die "verify: java.lang.Integer is not a value class here; is JAVA_28_HOME a Valhalla build?"
    for name in ${VALUE_CLASSES//,/ }; do
        grep -qx "$name=true" <<<"$answer" || die "verify: $name is not a value class"
    done
    for name in ${IDENTITY_CLASSES//,/ }; do
        grep -qx "$name=false" <<<"$answer" || die "verify: $name is not an identity class"
    done

    kill "$app" 2>/dev/null || true
    wait "$app" 2>/dev/null || true
    trap - EXIT
    info "verify: all checks passed"
}

write_build_manifest() {
    local started="$1" seconds="$2" dir="$TARGET_DIR/builds"
    mkdir -p "$dir"
    local args=(
        "variant=$VARIANT"
        "started=$started"
        "duration_s:=$seconds"
        "steps=$STEPS"
        "hibernate.ref=${HIBERNATE_REF_RESOLVED:-}"
        "hibernate.sha=${HIBERNATE_SHA:-}"
        "hibernate.version=$CUSTOM_VERSION"
        "hibernate.marker=$MARKER"
        "quarkus.ref=$QUARKUS_REF"
        "quarkus.sha=$QUARKUS_SHA"
        "preview.lib:=$LIB_PREVIEW"
        "preview.app:=$APP_PREVIEW"
        "preview.run:=$RUN_PREVIEW"
        "value_classes=$VALUE_CLASSES"
        "identity_classes=$IDENTITY_CLASSES"
        "preview_class_files=${VERIFY_PREVIEW_COUNTS[*]}"
        "jdk.java28=$(java_version "$JAVA_28_HOME")"
        "jdk.java25=$(java_version "$JAVA_25_HOME")"
        "jdk.sha=$(git_sha "$JDK_REPO" HEAD)"
        "colata.sha=$(git_sha "$MW_HOME" HEAD)"
        "m2_repo=$M2_REPO"
        "verified:=true"
    )
    java_tool tools/Manifest.java "$dir/$VARIANT.json" "${args[@]}"
    info "build record: $dir/$VARIANT.json"
}
