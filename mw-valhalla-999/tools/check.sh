#!/usr/bin/env bash
#
# check.sh: enforce the conventions in CONVENTIONS.md. Run before every commit; CI runs it on every push.
#
# Usage:
#   tools/check.sh            all checks; exit 1 if any fails (make check, pre-commit hook)
#   tools/check.sh --ci       all checks, and missing tools (shellcheck, JDK 25) count as failures
#   tools/check.sh --quick    fast structural checks only, as warnings (build.sh and run-benchmark.sh run this)
#
# The pre-commit hook (installed by --quick into the colata repo unless one exists or MW_NO_HOOK=1) runs
# tools/check.sh when a commit touches mw-valhalla-999/. Bypass once with `git commit --no-verify`.

set -uo pipefail
# shellcheck source=common.sh
source "$(dirname "$0")/common.sh"

MODE=full
case "${1:-}" in
    --quick) MODE=quick ;;
    --ci)    MODE=ci ;;
    "")      ;;
    --help)  sed -n '2,/^$/{ s/^# \{0,1\}//; p }' "$0"; exit 0 ;;
    *)       die "unknown option: $1" ;;
esac

cd "$MW_HOME" || exit 1
failures=0
pass() { [[ "$MODE" == quick ]] || echo "  ok    $*"; }
fail() {
    if [[ "$MODE" == quick ]]; then
        echo "WARNING (tools/check.sh): $*" >&2
    else
        echo "  FAIL  $*" >&2
        failures=$((failures + 1))
    fi
}

# tracked files of this folder (fallback: all files, e.g. in an export without .git)
if git rev-parse --git-dir >/dev/null 2>&1; then
    mapfile -t FILES < <(git ls-files --cached --others --exclude-standard -- . | sort -u)
else
    mapfile -t FILES < <(find . -type f -not -path './target/*' | sed 's#^\./##' | sort)
fi
not_archived() { grep -v -E '^archive-[^/]+/' ; }

# 1. the root holds only entry points and docs
ROOT_ALLOWED=" .ignore AGENTS.md CONVENTIONS.md README.md Makefile build.sh run-benchmark.sh compare.sh config build-support alloc-profiling tools results context reproducers "
bad=""
for f in "${FILES[@]}"; do
    top="${f%%/*}"
    [[ "$top" == archive-* ]] && continue
    [[ "$ROOT_ALLOWED" == *" $top "* ]] || bad+=" $top"
done
bad="$(tr ' ' '\n' <<<"$bad" | sort -u | tr '\n' ' ')"
if [[ -z "${bad// /}" ]]; then pass "root holds only the allowed entries"
else fail "unexpected entries at the root:$bad (move them into a folder, or add them to ROOT_ALLOWED and CONVENTIONS.md)"; fi

# 2. no new Python (gdb scripts are the exception)
PY_ALLOWED=" alloc-profiling/alloc-exp/probe/alloc_ctx_gdb.py "
bad=""
while IFS= read -r f; do [[ "$PY_ALLOWED" == *" $f "* ]] || bad+=" $f"; done < <(printf '%s\n' "${FILES[@]}" | not_archived | grep -E '\.py$')
if [[ -z "$bad" ]]; then pass "no Python outside the allowed gdb script"
else fail "Python files (write Java instead, see AGENTS.md):$bad"; fi

# 3. no raw data in git
bad=""
while IFS= read -r f; do
    [[ -f "$f" ]] || continue
    case "$f" in
        *.hprof|*.jfr|*.raw|*.perf.map|*.log|*.collapsed|*.scopes) bad+=" $f" ;;
        *) (( $(stat -c %s "$f") > 5000000 )) && bad+=" $f(>5MB)" ;;
    esac
done < <(printf '%s\n' "${FILES[@]}" | not_archived)
if [[ -z "$bad" ]]; then pass "no raw run data"
else fail "raw data must stay in ~/e2e-runs, commit a text summary instead:$bad"; fi

# 4. every archive folder tells agents to skip it
bad=""
for d in archive-*/; do
    [[ -d "$d" ]] || continue
    [[ -f "$d/AGENTS.md" ]] || bad+=" $d"
done
if [[ -z "$bad" ]]; then pass "archive folders have AGENTS.md"
else fail "archive folders without AGENTS.md:$bad"; fi

# 5. variants and environments load
bad=""
for f in "$VARIANTS_DIR"/*.env; do
    n="$(basename "$f" .env)"
    ( load_variant "$n" ) >/dev/null 2>&1 || bad+=" $f"
done
for f in config/envs/*.env; do
    n="$(basename "$f" .env)"
    ( load_env "$n" ) >/dev/null 2>&1 || bad+=" $f"
done
if [[ -z "$bad" ]]; then pass "variant and environment files are valid"
else fail "invalid config files (load them with build.sh --check to see why):$bad"; fi

# 6. README status is not older than the newest result or context note
status_date="$(grep -oP '^## Status \(updated \K[0-9]{4}-[0-9]{2}-[0-9]{2}' README.md 2>/dev/null | head -1)"
newest="$(git log -1 --format=%cs -- results context 2>/dev/null)"
if [[ -z "$status_date" ]]; then
    fail "README.md has no '## Status (updated YYYY-MM-DD)' heading"
elif [[ -n "$newest" && "$newest" > "$status_date" ]]; then
    fail "README.md Status ($status_date) is older than the last change to results/ or context/ ($newest); update it"
else
    pass "README.md Status is current ($status_date)"
fi

if [[ "$MODE" == quick ]]; then
    # install the pre-commit hook once, so that these checks run without anyone remembering them
    if [[ -z "${MW_NO_HOOK:-}" ]] && git rev-parse --git-dir >/dev/null 2>&1; then
        hooks="$(git rev-parse --git-path hooks)"
        if [[ -z "$(git config core.hooksPath)" && ! -e "$hooks/pre-commit" ]]; then
            mkdir -p "$hooks"
            cat > "$hooks/pre-commit" <<'HOOK'
#!/usr/bin/env bash
# Installed by mw-valhalla-999/tools/check.sh. Runs its checks when a commit touches mw-valhalla-999/.
if git diff --cached --name-only | grep -q '^mw-valhalla-999/'; then
    exec "$(git rev-parse --show-toplevel)/mw-valhalla-999/tools/check.sh"
fi
HOOK
            chmod +x "$hooks/pre-commit"
            echo "tools/check.sh: installed a pre-commit hook in $hooks (checks commits touching mw-valhalla-999/)" >&2
        fi
    fi
    exit 0
fi

# 7. shell scripts parse and pass shellcheck (results/ holds records, archive-* is frozen)
mapfile -t SCRIPTS < <(printf '%s\n' "${FILES[@]}" | not_archived | grep -v '^results/' | grep -E '\.sh$')
bad=""
for f in "${SCRIPTS[@]}"; do bash -n "$f" 2>/dev/null || bad+=" $f"; done
if [[ -z "$bad" ]]; then pass "shell scripts parse"; else fail "bash -n fails:$bad"; fi
if command -v shellcheck >/dev/null 2>&1; then
    if shellcheck -x -S warning "${SCRIPTS[@]}" >/tmp/mw-shellcheck.$$ 2>&1; then
        pass "shellcheck (${#SCRIPTS[@]} scripts)"
    else
        cat /tmp/mw-shellcheck.$$ >&2
        fail "shellcheck reported problems"
    fi
    rm -f /tmp/mw-shellcheck.$$
elif [[ "$MODE" == ci ]]; then
    fail "shellcheck is not installed"
else
    echo "  skip  shellcheck is not installed" >&2
fi

# 8. entry points answer --help
bad=""
for f in build.sh run-benchmark.sh compare.sh; do
    "./$f" --help >/dev/null 2>&1 || bad+=" $f"
done
if [[ -z "$bad" ]]; then pass "entry points answer --help"; else fail "--help fails:$bad"; fi

# 9. Java tools compile, markdown links resolve, golden tests pass (needs JDK 25)
if [[ -n "$JAVA_25_HOME" && -x "$JAVA_25_HOME/bin/javac" ]]; then
    cp="$(tools/jjq.sh)" || cp=""
    if [[ -z "$cp" ]]; then
        fail "jjq is not available (tools/jjq.sh)"
    else
        tmp="$(mktemp -d)"
        bad=""
        while IFS= read -r f; do
            "$JAVA_25_HOME/bin/javac" -nowarn -cp "$cp" -d "$tmp/$(basename "$f" .java)" "$f" >/dev/null 2>&1 || bad+=" $f"
        done < <(printf '%s\n' "${FILES[@]}" | not_archived | grep -E '^(tools|alloc-profiling/tools)/[^/]+\.java$')
        rm -rf "$tmp"
        if [[ -z "$bad" ]]; then pass "Java tools compile"; else fail "javac fails:$bad"; fi

        if java_tool tools/CheckLinks.java "$MW_HOME" >/tmp/mw-links.$$ 2>&1; then
            pass "relative links in Markdown files resolve"
        else
            cat /tmp/mw-links.$$ >&2
            fail "broken Markdown links"
        fi
        rm -f /tmp/mw-links.$$

        if tools/test.sh >/tmp/mw-tests.$$ 2>&1; then
            pass "tool tests ($(grep -c '^ok' /tmp/mw-tests.$$) passed)"
        else
            cat /tmp/mw-tests.$$ >&2
            fail "tool tests failed"
        fi
        rm -f /tmp/mw-tests.$$
    fi
elif [[ "$MODE" == ci ]]; then
    fail "JAVA_25_HOME is not set"
else
    echo "  skip  Java checks: JAVA_25_HOME is not set" >&2
fi

if (( failures > 0 )); then
    echo "tools/check.sh: $failures check(s) failed" >&2
    exit 1
fi
echo "tools/check.sh: all checks passed"
