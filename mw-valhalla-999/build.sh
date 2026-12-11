#!/usr/bin/env bash
#
# build.sh: build Hibernate ORM and Quarkus for one variant, then verify the result.
#
# Replaces build-custom-hibernate-quarkus.sh, build-with-preview.sh and build-no-preview.sh
# (archived in archive-2026-12-pre-reorg/). The quickstart app built at the end only validates
# the libraries; the benchmark itself runs with run-benchmark.sh.
#
# Usage:
#   ./build.sh [--variant <name>] [--steps <list>] [--clean] [--check]
#
# Options:
#   --variant <name>   config/variants/<name>.env (default: baseline)
#   --steps <list>     comma-separated, in this order: jdk,hibernate,quarkus,verify
#                      default: hibernate,quarkus,verify
#                      jdk runs `CONF=release make configure images` in this folder
#   --clean            clean Gradle/Maven builds (pre-reorg --with-clean)
#   --check            only run the preflight checks and print what would be built
#   --help             this text
#
# What it does:
#   hibernate  worktree $WORKTREES/hibernate-orm/<variant> at HIBERNATE_REF (committed state only),
#              version <quarkus' hibernate version>-<variant>, published to $M2_REPO
#   quarkus    worktree $WORKTREES/quarkus/shared at QUARKUS_REF with hibernate-orm.version bumped,
#              the modules the benchmark needs, installed to $M2_REPO
#   verify     quickstart copy in target/verify-app/<variant>: dependency tree, class-file versions,
#              runtime version marker, VALUE_CLASSES / IDENTITY_CLASSES; any failure stops the build
#   Writes target/builds/<variant>.json (refs, SHAs, versions, checks), which run-benchmark.sh records.
#
# Your own checkouts in ~/src are never reset, cleaned or edited. Settings: config/defaults.env.

set -euo pipefail
# shellcheck source=tools/common.sh
source "$(dirname "$0")/tools/common.sh"
# shellcheck source=build-support/hibernate.sh
source "$MW_HOME/build-support/hibernate.sh"
# shellcheck source=build-support/quarkus.sh
source "$MW_HOME/build-support/quarkus.sh"
# shellcheck source=build-support/verify.sh
source "$MW_HOME/build-support/verify.sh"

VARIANT_NAME=baseline
STEPS=hibernate,quarkus,verify
CLEAN=false
CHECK_ONLY=false

while [[ $# -gt 0 ]]; do
    case "$1" in
        --variant) VARIANT_NAME="$2"; shift 2 ;;
        --steps)   STEPS="$2";        shift 2 ;;
        --clean)   CLEAN=true;        shift ;;
        --check)   CHECK_ONLY=true;   shift ;;
        --help)    sed -n '2,/^$/{ s/^# \{0,1\}//; p }' "$0"; exit 0 ;;
        *)         die "unknown option: $1 (see --help)" ;;
    esac
done

has_step() { [[ ",$STEPS," == *",$1,"* ]]; }
for s in ${STEPS//,/ }; do
    [[ " jdk hibernate quarkus verify " == *" $s "* ]] || die "unknown step '$s' (jdk, hibernate, quarkus, verify)"
done

load_variant "$VARIANT_NAME"
"$MW_HOME/tools/check.sh" --quick

# ── preflight ────────────────────────────────────────────────────────────────

info "preflight"
require_cmd git curl sed grep unzip
require_java25
require_repo "$QUARKUS_REPO"
QUARKUS_SHA="$(git_sha "$QUARKUS_REPO" "$QUARKUS_REF")"
[[ -n "$QUARKUS_SHA" ]] || die "QUARKUS_REF '$QUARKUS_REF' is not a commit in $QUARKUS_REPO"
ORIGINAL_VERSION="$(git -C "$QUARKUS_REPO" show "$QUARKUS_SHA:pom.xml" | grep -oP '<hibernate-orm\.version>\K[^<]+' | head -1)"
[[ -n "$ORIGINAL_VERSION" ]] || die "no <hibernate-orm.version> in $QUARKUS_REPO/pom.xml at $QUARKUS_SHA"
CUSTOM_VERSION="${ORIGINAL_VERSION}-${VARIANT}"
MARKER="MW-VALHALLA-${VARIANT}"

if has_step hibernate || has_step verify; then
    require_repo "$HIBERNATE_REPO"
    HIBERNATE_REF_RESOLVED="${HIBERNATE_REF:-${ORIGINAL_VERSION%.Final}}"
    HIBERNATE_SHA="$(git_sha "$HIBERNATE_REPO" "$HIBERNATE_REF_RESOLVED")"
    if [[ -z "$HIBERNATE_SHA" && -z "$HIBERNATE_REF" ]]; then
        info "fetching tags in $HIBERNATE_REPO to find $HIBERNATE_REF_RESOLVED"
        git -C "$HIBERNATE_REPO" fetch --tags --quiet
        HIBERNATE_SHA="$(git_sha "$HIBERNATE_REPO" "$HIBERNATE_REF_RESOLVED")"
    fi
    [[ -n "$HIBERNATE_SHA" ]] || die "HIBERNATE_REF '$HIBERNATE_REF_RESOLVED' is not a commit in $HIBERNATE_REPO"
fi
if has_step quarkus || has_step verify; then
    require_java28
fi
if has_step verify; then
    require_repo "$QUICKSTART_REPO"
    [[ -d "$QUICKSTART_REPO/hibernate-orm-quickstart" ]] || die "no hibernate-orm-quickstart in $QUICKSTART_REPO"
fi

echo "============================================================"
echo " Variant:            $VARIANT ($VARIANTS_DIR/$VARIANT.env)"
echo " Steps:              $STEPS"
echo " Quarkus:            $QUARKUS_REF = $QUARKUS_SHA"
echo " Hibernate expected: $ORIGINAL_VERSION"
echo " Hibernate source:   ${HIBERNATE_REF_RESOLVED:-} = ${HIBERNATE_SHA:-}"
echo " Hibernate built as: $CUSTOM_VERSION (marker $MARKER)"
echo " Preview:            lib=$LIB_PREVIEW app=$APP_PREVIEW run=$RUN_PREVIEW"
echo " Maven repository:   $M2_REPO"
echo "============================================================"

if [[ "$CHECK_ONLY" == true ]]; then
    info "--check: preflight passed, nothing built"
    exit 0
fi

# ── steps ────────────────────────────────────────────────────────────────────

started="$(date -Is)"
SECONDS=0
if has_step jdk; then
    info "jdk: CONF=release make configure images (JDK_HOME=$JDK_REPO)"
    (cd "$MW_HOME" && CONF=release make configure images JDK_HOME="$JDK_REPO")
fi
has_step hibernate && build_hibernate
has_step quarkus && build_quarkus
if has_step verify; then
    verify_build
    write_build_manifest "$started" "$SECONDS"
fi
info "build.sh done in $((SECONDS / 60)) min ($STEPS)"
