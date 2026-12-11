#!/usr/bin/env bash

set -e

mkdir -p /tmp/cache-bnd
cd /tmp/cache-bnd

cat > settings.gradle <<'EOF'
pluginManagement {
    repositories {
        gradlePluginPortal()
        mavenCentral()
    }
}
EOF

cat > build.gradle <<'EOF'
plugins {
    id 'biz.aQute.bnd.builder' version '7.2.1'
}
EOF

# Gradle wrapper of the Hibernate checkout being built (build.sh passes its worktree)
HIBERNATE_DIR="${HIBERNATE_DIR:-$HOME/src/hibernate-orm}"
cp "$HIBERNATE_DIR/gradlew" .
cp -r "$HIBERNATE_DIR/gradle" .
JAVA_HOME=$JAVA_25_HOME ./gradlew help
