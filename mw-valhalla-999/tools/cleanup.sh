#!/usr/bin/env bash
#
# cleanup.sh: stop what a benchmark run leaves behind after a timeout, a crash or Ctrl-C:
# qDup, the app (quarkus-run.jar), Hyperfoil, bpftrace, async-profiler, the stat monitors, and the
# database and observability containers (scripts/infra.sh -d in the harness).
#
# Usage: tools/cleanup.sh [--dry-run]
#
# It is a script file on purpose: `pkill -f <pattern>` typed on a command line also matches, and kills, the shell
# that runs it.

set -uo pipefail
# shellcheck source=common.sh
source "$(dirname "$0")/common.sh"

DRY_RUN=false
[[ "${1:-}" == --dry-run ]] && DRY_RUN=true
[[ "${1:-}" == --help ]] && { sed -n '2,/^$/{ s/^# \{0,1\}//; p }' "$0"; exit 0; }

PATTERNS=(qDup quarkus-run.jar hyperfoil bpftrace asprof 'pidstat -u -w -t' 'mpstat ' 'vmstat ')

pids=()
for p in "${PATTERNS[@]}"; do
    while IFS= read -r pid; do
        [[ -z "$pid" || "$pid" == "$$" || "$pid" == "$PPID" ]] && continue
        echo "  $pid  $(ps -o args= -p "$pid" 2>/dev/null | cut -c1-120)"
        pids+=("$pid")
    done < <(pgrep -f -- "$p" || true)
done

if [[ ${#pids[@]} -eq 0 ]]; then
    echo "cleanup: no leftover benchmark processes"
elif [[ "$DRY_RUN" == true ]]; then
    echo "cleanup: --dry-run, would stop the processes above"
else
    kill -TERM "${pids[@]}" 2>/dev/null
    sudo -n kill -TERM "${pids[@]}" 2>/dev/null   # bpftrace runs as root
    sleep 5
    for pid in "${pids[@]}"; do
        if kill -0 "$pid" 2>/dev/null; then
            kill -KILL "$pid" 2>/dev/null || sudo -n kill -KILL "$pid" 2>/dev/null
        fi
    done
    echo "cleanup: stopped ${#pids[@]} process(es)"
fi

infra="$HARNESS_REPO/scripts/infra.sh"
if [[ -x "$infra" ]]; then
    if [[ "$DRY_RUN" == true ]]; then
        echo "cleanup: --dry-run, would run $infra -d"
    else
        (cd "$HARNESS_REPO/scripts" && ./infra.sh -d) || warn "$infra -d failed"
    fi
fi
