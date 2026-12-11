# shellcheck shell=bash
# Shared functions for build.sh, run-benchmark.sh, compare.sh and the scripts in tools/.
# Source it, do not run it. It loads config/defaults.env.

MW_HOME="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export MW_HOME

die()  { echo "ERROR: $*" >&2; exit 1; }
warn() { echo "WARNING: $*" >&2; }
info() { echo ">>> $*"; }

# shellcheck source=../config/defaults.env
source "$MW_HOME/config/defaults.env"

# ── variants ─────────────────────────────────────────────────────────────────

VARIANT_KEYS=(HIBERNATE_REF QUARKUS_REF LIB_PREVIEW APP_PREVIEW RUN_PREVIEW VALUE_CLASSES IDENTITY_CLASSES WATCH_CLASSES)

# load_variant <name>: sets VARIANT and the VARIANT_KEYS variables from config/variants/<name>.env
load_variant() {
    local name="$1" file line key k
    file="$VARIANTS_DIR/$name.env"
    [[ "$name" =~ ^[a-z0-9][a-z0-9-]*$ ]] || die "variant name '$name': use lowercase letters, digits and '-'"
    [[ -f "$file" ]] || die "no variant file $file (see config/variants/README.md)"
    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line%%#*}"
        [[ -z "${line//[[:space:]]/}" ]] && continue
        key="${line%%=*}"
        [[ " ${VARIANT_KEYS[*]} " == *" $key "* ]] || die "$file: unknown key '$key' (see config/variants/README.md)"
    done < "$file"
    for k in "${VARIANT_KEYS[@]}"; do unset "$k"; done
    # shellcheck disable=SC1090
    source "$file"
    for k in "${VARIANT_KEYS[@]}"; do
        [[ -v $k ]] || die "$file: missing $k"
    done
    for k in LIB_PREVIEW APP_PREVIEW RUN_PREVIEW; do
        [[ "${!k}" == true || "${!k}" == false ]] || die "$file: $k must be true or false"
    done
    if [[ "$LIB_PREVIEW" == true && ( "$APP_PREVIEW" != true || "$RUN_PREVIEW" != true ) ]]; then
        die "$file: LIB_PREVIEW=true requires APP_PREVIEW=true and RUN_PREVIEW=true"
    fi
    if [[ "$APP_PREVIEW" == true && "$RUN_PREVIEW" != true ]]; then
        die "$file: APP_PREVIEW=true requires RUN_PREVIEW=true"
    fi
    [[ -n "$QUARKUS_REF" ]] || die "$file: QUARKUS_REF must not be empty (HEAD is fine)"
    VARIANT="$name"
    export VARIANT
}

# ── environments (metal, vm) ─────────────────────────────────────────────────

ENV_KEYS=(ENV_DESCRIPTION CPUS_APP CPUS_DB CPUS_FIRST_REQUEST CPUS_LOAD_GEN CPUS_MONITORING CPUS_OTEL SUPPORTS_BPF RUN_TIMEOUT_MIN EPSILON_HEAP)

detect_env() {
    if command -v systemd-detect-virt >/dev/null 2>&1 && systemd-detect-virt --vm --quiet; then
        echo vm
    else
        echo metal
    fi
}

# load_env <name|auto>: sets ENV_NAME and the ENV_KEYS variables from config/envs/<name>.env.
# CPUS_* set in the environment win over the file.
load_env() {
    local name="$1" file k saved=()
    if [[ "$name" == auto ]]; then
        name="$(detect_env)"
        info "environment: $name (auto-detected; use --env to choose)"
    fi
    file="$MW_HOME/config/envs/$name.env"
    [[ -f "$file" ]] || die "no environment file $file"
    for k in CPUS_APP CPUS_DB CPUS_FIRST_REQUEST CPUS_LOAD_GEN CPUS_MONITORING CPUS_OTEL; do
        [[ -n "${!k:-}" ]] && saved+=("$k=${!k}")
    done
    # shellcheck disable=SC1090
    source "$file"
    for k in "${saved[@]}"; do
        export "${k?}"
        info "override from environment: $k"
    done
    for k in "${ENV_KEYS[@]}"; do
        [[ -n "${!k:-}" ]] || die "$file: missing $k"
    done
    ENV_NAME="$name"
    export ENV_NAME
}

# ── checks ───────────────────────────────────────────────────────────────────

require_cmd() {
    local c
    for c in "$@"; do command -v "$c" >/dev/null 2>&1 || die "'$c' is not installed"; done
}

require_java25() {
    [[ -n "$JAVA_25_HOME" ]] || die "JAVA_25_HOME is not set; it must point to a JDK 25 (runs Gradle and tools/)"
    [[ -x "$JAVA_25_HOME/bin/java" ]] || die "JAVA_25_HOME=$JAVA_25_HOME has no bin/java"
    "$JAVA_25_HOME/bin/java" -version 2>&1 | grep -q 'version "25' \
        || die "JAVA_25_HOME=$JAVA_25_HOME is not a JDK 25"
}

require_java28() {
    [[ -x "$JAVA_28_HOME/bin/java" ]] \
        || die "no snapshot JDK at JAVA_28_HOME=$JAVA_28_HOME (build it: CONF=release make configure images)"
}

require_repo() {
    git -C "$1" rev-parse --git-dir >/dev/null 2>&1 || die "$1 is not a git checkout"
}

# git_sha <repo> <ref>: the commit a ref points to, or nothing
git_sha() {
    git -C "$1" rev-parse --verify --quiet "$2^{commit}" 2>/dev/null || true
}

# java_version <java home>: the version lines of a JDK, on one line
java_version() {
    "$1/bin/java" -version 2>&1 | grep -v '^Picked up' | head -2 | paste -sd ' ' -
}

# java_tool <path relative to MW_HOME> [args...]: run a single-file Java tool with jjq on the class path
java_tool() {
    local tool="$1"
    shift
    "$JAVA_25_HOME/bin/java" -cp "$("$MW_HOME/tools/jjq.sh")" "$MW_HOME/$tool" "$@"
}

# ── worktrees owned by build.sh ──────────────────────────────────────────────

# ensure_worktree <repo> <dir> <sha> <path build.sh may change>...
# Creates <dir> as a detached worktree of <repo>, or moves an existing one to <sha>. An existing worktree may
# only differ from its commit in the listed paths (the files build.sh patches); anything else stops the build,
# so that edits made by hand in a worktree are never thrown away.
ensure_worktree() {
    local repo="$1" dir="$2" sha="$3"
    shift 3
    local allowed=" $* " path common_dir repo_dir
    if [[ ! -e "$dir/.git" ]]; then
        mkdir -p "$(dirname "$dir")"
        git -C "$repo" worktree add --detach "$dir" "$sha"
        touch "$dir/.mw-valhalla-worktree"
        return
    fi
    [[ -f "$dir/.mw-valhalla-worktree" ]] || die "$dir exists but was not created by build.sh; move it away"
    common_dir="$(cd "$dir" && cd "$(git rev-parse --git-common-dir)" && pwd)"
    repo_dir="$(cd "$repo" && cd "$(git rev-parse --git-common-dir)" && pwd)"
    [[ "$common_dir" == "$repo_dir" ]] || die "$dir is a worktree of another repository than $repo"
    while IFS= read -r path; do
        [[ -z "$path" ]] && continue
        [[ "$allowed" == *" $path "* ]] \
            || die "$dir has changes in $path that build.sh did not make; commit them in $repo and rebuild"
    done < <(git -C "$dir" diff --name-only HEAD)
    git -C "$dir" checkout --quiet --force --detach "$sha"
}
