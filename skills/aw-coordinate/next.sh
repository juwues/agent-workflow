#!/usr/bin/env bash
# Coordinator helper: settle a finished worker and start the next queued task in ONE call (aw-coordinate
# sections 2 and 6). Replaces the manual release / release-port / spec / task-create / worker-start sequence.
# Orca V3 (1.4.246+): reading mail with `check` acknowledges it and Orca wakes the coordinator, so there is no ack
# step and no waiter to re-arm; a legacy --delivery flag is accepted and ignored.
#
#   next.sh settle --dispatch <id> --ledger <dir> [--port <p>] [--run <run_id>] [--max <n>]
#        1 proof     worker-show: the dispatch must be completed or failed (a worker_done was accepted); else
#                    exit 2 and nothing is touched. Read the worker_done message (msgs.sh) before calling.
#        2 release   worker-release (idempotent; Orca would also close the worker ~2 min after worker_done)
#        3 port      spec.sh release-port <p> (with --port)
#        4 start     the queue, below
#   next.sh start  --ledger <dir> [--run <run_id>] [--max <n>]     only step 4 (first wave, or after queueing)
#   next.sh queue  --ledger <dir> "<task title>" <spec.sh args, without --ledger> [-- <worker-start args>]
#        append a runnable task, e.g.
#          next.sh queue --ledger L "#7 lead" lead 7 --tier Standard --model sonnet -- --agent claude --model sonnet \
#                  --worktree new-top-level --name fix-7-x
#        worker-start args default to `--agent claude`. Each arg is kept whole (spaces are fine, e.g. --tier "Fix - 3
#        mediums"); an arg must not contain a tab or newline (use --extra <file> for long text).
#        Queue only tasks whose dependencies are done: the queue order is the start order.
#        Title convention the duplicate guard reads: `#<n> <stage>`; a batch names every issue up front: `#9+#11 lead (batch)`.
#
#   next.sh watch  --dispatch <id> [--dispatch <id>...] [--interval <s>] [--max-secs <s>] [--run <run_id>]
#        fallback when this session gets no Orca wake (e.g. it runs as a background job): run it as a background
#        command; it polls worker-show (takes no mail) and exits 0 with `changed: <dispatch> <status>` when a dispatch
#        is no longer in the status it had at the first look (or already completed/failed then). Exit 2 `unchanged`
#        after --max-secs (default: until a change), 1 on an unreadable worker-show.
#   --force (start, settle): start a queued task although a non-terminal Task of any Run of the repo already names its issue.
#   Machine budget (start, settle): besides the Run's slots, a queued task starts only while the dispatched top-level workers
#     of EVERY Run on this machine (a lead's helpers take no slot; starts of this call count) are below WF_MACHINE_MAX_WORKERS
#     (default 6, 0 = off) and the 5-minute load average is not above WF_LOAD_MAX (default auto = 1.5 x CPUs, 0 = off). A hold
#     leaves the task queued, prints `held: <reason>` and exits 0. When nothing of this Run is running (no worker report will
#     wake the coordinator) the end line says so: run `next.sh start --wait <secs> ...` as a background command. An unreadable
#     machine listing or load reading is a warning on stderr, never a hold.
#   --wait <secs> (start, settle): while held and no worker of this Run is running, poll every NEXT_POLL seconds (default 30)
#     for that long; starts when the budget frees, else ends with the `held:` line. Run it in the background (foreground limit 2 min).
#     With a worker of this Run running it returns at once (a stderr line says so): that worker's report wakes the coordinator.
#   Heavy jobs (#230): a project (or the global settings file, for every repo of the machine) may define `wf_heavy_jobs`, which
#     prints one line per heavy non-worker job running now (a native build, a booted simulator, a build daemon); each non-blank
#     line takes one slot of WF_MACHINE_MAX_WORKERS beside the workers, and the held line names them. It runs once per call (and
#     at each --wait poll), only while the cap is on and the worker list is readable; a non-zero exit or a run over
#     NEXT_HEAVY_SECS (default 10) warns on stderr and counts 0. End it with `return 0` (a last `pgrep ... && echo` fails).
#   --ignore-budget (start, settle): skip the machine budget for this call.
#   next.sh budget: read-only, what a start would see now: workers, heavy jobs, cap, load and `budget: free | held: <reason>`
#     (check a project's wf_heavy_jobs with it); no --ledger, touches nothing.
#
# Step 5 starts queued tasks while a slot is free (dispatched top-level workers in the Run < --max, default WF_MAX_WORKERS;
# a worker's own helpers take no slot)
# and a port is free (spec.sh exit 3 leaves the task queued): spec.sh > <ledger>/<n>-<stage>.spec, task-create,
# worker-start. A stage that runs again for an issue never overwrites the earlier round: the first start is <n>-<stage>.spec,
# later starts are <n>-<stage>-<k>.spec (k counts spec files, a failed start takes one); the `started:` line names the spec path.
# Model and effort per Dispatch come from `worker-show` (SKILL.md, final report), not from a copy of the start reply.
# A queued task whose issue (`#<n>` leading the title, `#7+#8` batch titles included, or the spec's own `Issue #<n>` header) another
# non-terminal Task of any Run of the repo already names is skipped as `duplicate` (failed-starts, exit 1 at the end): a second
# coordinator, a rerun or a repeated `tandem push ... start` must not start a second lead. A Task whose spec names another
# repo (`WF_REPO=<other>`) does not count; a spec without a readable `WF_REPO=<owner/repo>` does. A failed step is never retried and never hidden: the task goes to <ledger>/failed-starts, the
# script exits 1 and names the stage (spec | task-create | start). A port reserved for a failed start stays
# reserved until you have checked `worker-list` (an outcome_unknown start may be running).
# Every run ends with the end-turn line: end your turn, Orca wakes you when a worker reports, asks or stops.
# Exit: 0 ok (also: queue empty, slots full, no free port), 1 stage failed or a duplicate skipped, 2 not settled, 64 usage.
set -uo pipefail
DIR=$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
# shellcheck source=../../bin/lib.sh
BIN="$DIR/../../bin" # the shared scripts (lib.sh, decide.sh, proto-serve.sh)
. "$BIN/lib.sh"

run=""
NOWAKE=""
endturn() {
  if [ -n "$NOWAKE" ]; then # held by the machine budget with no worker of this Run running: Orca has nothing to wake us with
    echo "next: end your turn; no worker of this Run is running, so nothing wakes you: run \`$NOWAKE\` as a background command (it exits when the budget frees)"
  else echo "next: end your turn; Orca wakes you when a worker reports, asks or stops (never run check --wait)"; fi
}
die() { echo "next.sh: $*" >&2; exit 64; }
fail() { # fail <stage> <message> [exit code]
  declare -F flush_starts >/dev/null && flush_starts # launched starts still run; collect them, never lose a started line
  echo "next.sh: stage $1 failed: $2" >&2; endturn; exit "${3:-1}"
}

TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
orca_o() { # orca_o <stage> <orchestration args...>: stdout in $TMP/out; fail the stage on a non-zero exit
  local stage=$1; shift
  orca orchestration "$@" >"$TMP/out" 2>"$TMP/err" || fail "$stage" "orca orchestration $1 exited non-zero: $(head -c 400 "$TMP/err" "$TMP/out" | tr '\n' ' ')"
}
run_flag() { [ -n "$run" ] && echo "--run $run"; return 0; }

cmd=${1:-}
[ -n "$cmd" ] || { sed -n '2,59p' "$0" | sed 's/^# \{0,1\}//'; exit 64; }
shift

if [ "$cmd" = queue ]; then
  [ "${1:-}" = --ledger ] && [ -n "${2:-}" ] || die "queue: --ledger <dir> first"
  ledger=$2; shift 2
  title=${1:-}; [ -n "$title" ] || die "queue: task title missing"
  shift
  spec=(); start=()
  while [ $# -gt 0 ] && [ "$1" != -- ]; do spec+=("$1"); shift; done
  [ "${1:-}" = -- ] && shift
  start=("$@")
  # the default before any "${start[@]}": bash 3.2 (macOS) fails an empty array under set -u as unbound
  [ ${#start[@]} -gt 0 ] || start=(--agent claude)
  [ ${#spec[@]} -ge 2 ] || die "queue: spec.sh args need <stage> <issue>"
  for ((i = 0; i < ${#spec[@]}; i++)); do # a missing notes file now, not a silently note-less spec at the later start
    [ "${spec[i]}" = --extra ] && [ ! -r "${spec[i+1]:-}" ] && die "queue: --extra file not readable: ${spec[i+1]:-}"
  done
  for a in "${start[@]}"; do [ "$a" = --force ] && die "queue: --force is a next.sh start/settle flag, not a worker-start arg (worker-start would fail); pass it to 'next.sh start --force'"; done
  # a design round runs on a worktree the coordinator made: a worker's own new worktree goes when Orca closes the worker,
  # and the preview served from it with it (#177)
  mkwt="--worktree new-top-level --name <branch>"
  [ "${spec[0]}" != design ] || mkwt="--worktree path:<wt> of a worktree you made first: orca worktree create --name proto-<n>-<slug> --branch proto/<n>-<slug> --issue <n>"
  case "${spec[0]}" in lead | design | sprint | harden) # the main checkout: a lead renames (sprint, harden: resets) its branch there and breaks the next pull (retro 2026-11-23)
    for ((i = 0; i < ${#start[@]}; i++)); do
      { [ "${start[i]}" = --worktree ] && [ "${start[i+1]:-}" = current ]; } || [ "${start[i]}" = --worktree=current ] &&
        die "queue: a ${spec[0]} never runs with --worktree current (that is the main checkout): use $mkwt"
      [ "${spec[0]}" = design ] || continue
      case "${start[i]} ${start[i+1]:-}" in --worktree\ new-top-level* | --worktree\ new-child* | --worktree=new-top-level\ * | --worktree=new-child\ *)
        die "queue: a design round never runs in a new worktree of its own (Orca removes it with the worker, and the preview served from it): use $mkwt" ;;
      esac
    done ;;
  esac
  mkdir -p "$ledger"
  # One queue line: title TAB spec args TAB start args; the args of a field are joined by US (0x1f), so they keep spaces.
  US=$'\x1f'; join() { local IFS=$US; printf '%s' "$*"; }
  for a in "$title" "${spec[@]}" "${start[@]}"; do
    case "$a" in *$'\t'* | *$'\n'* | *"$US"*) die "queue: an arg contains a tab/newline: use --extra <file>" ;; esac
  done
  printf '%s\t%s\t%s\n' "$title" "$(join "${spec[@]}")" "$(join "${start[@]}")" >>"$ledger/queue"
  echo "queued: $title ($(wc -l <"$ledger/queue" | tr -d ' ') in queue)"
  exit 0
fi

if [ "$cmd" = watch ]; then
  ds=(); interval=20; maxs=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --dispatch) ds+=("${2:?}"); shift 2 ;;
      --interval) interval=${2:?}; shift 2 ;;
      --max-secs) maxs=${2:?}; shift 2 ;;
      --run) shift 2 ;; # accepted for symmetry; worker-show needs only the dispatch
      *) die "watch: unknown flag $1" ;;
    esac
  done
  [ ${#ds[@]} -gt 0 ] || die "watch: --dispatch <id> required"
  case "$interval$maxs" in *[!0-9]* | "") die "watch: --interval and --max-secs are whole seconds" ;; esac
  first=(); t0=$SECONDS
  while :; do
    i=0
    for d in "${ds[@]}"; do
      orca_o watch worker-show --dispatch "$d" --json --full
      st=$(jq -r '.result.dispatch.status // empty' "$TMP/out" 2>/dev/null)
      [ -n "$st" ] || { echo "next.sh: watch: worker-show $d unreadable" >&2; exit 1; }
      if [ -z "${first[i]:-}" ]; then
        first[i]=$st
        case "$st" in completed | failed) echo "changed: $d $st"; exit 0 ;; esac
      elif [ "$st" != "${first[i]}" ]; then echo "changed: $d $st"; exit 0; fi
      i=$((i + 1))
    done
    if [ "$maxs" -gt 0 ] && [ $((SECONDS - t0)) -ge "$maxs" ]; then echo "unchanged: ${ds[*]}"; exit 2; fi
    sleep "$interval"
  done
fi

case "$cmd" in settle|start|budget) ;; *) die "unknown command '$cmd'" ;; esac
ledger=""; dispatch=""; port=""; max=""; force=0; DUP=""; wait=""; ignore=0
while [ $# -gt 0 ]; do
  case "$1" in
    --ledger) ledger=${2:?}; shift 2 ;;
    --dispatch) dispatch=${2:?}; shift 2 ;;
    --delivery) shift 2 ;; # legacy (pre-V3 ack), ignored
    --port) port=${2:?}; shift 2 ;;
    --run) run=${2:?}; shift 2 ;;
    --max) max=${2:?}; shift 2 ;;
    --force) force=1; shift ;;
    --wait) wait=${2:?}; shift 2 ;;
    --ignore-budget) ignore=1; shift ;;
    *) die "unknown flag $1" ;;
  esac
done
case "$wait" in *[!0-9]*) die "--wait takes whole seconds" ;; esac
[ "$cmd" = budget ] || [ -n "$ledger" ] || die "--ledger <run ledger dir> is required"
[ "$cmd" != settle ] || [ -n "$dispatch" ] || die "settle: --dispatch <id> is required"
# settle never creates the ledger: a relative or wrong --ledger would free the port in a stray dir and report success (#146)
[ "$cmd" != settle ] || [ -d "$ledger" ] || die "settle: ledger dir $ledger does not exist (pass the run's absolute ledger path)"
[ "$cmd" = budget ] || { mkdir -p "$ledger"; touch "$ledger/queue"; }
wf_load
max=${max:-${WF_MAX_WORKERS:-3}}

settle() {
  orca_o proof worker-show --dispatch "$dispatch" --json --full
  local st
  st=$(jq -r '.result.dispatch.status // empty' "$TMP/out" 2>/dev/null)
  case "$st" in
    completed | failed) echo "settled: $dispatch is $st" ;;
    *) fail proof "dispatch $dispatch is '${st:-unknown}', not completed/failed (no worker_done accepted): nothing released" 2 ;;
  esac
  orca_o release worker-release --dispatch "$dispatch" --json
  echo "released: $dispatch ($(grep -oE 'already_released|release_pending|release_unknown|released|retained' "$TMP/out" | head -1))"
  if [ -n "$port" ]; then
    freed=$(bash "$DIR/spec.sh" release-port "$port" --ledger "$ledger" 2>/dev/null) || fail port "spec.sh release-port $port"
    if [ -n "$freed" ]; then echo "port freed: $port"; else echo "port: no reservation for $port in $ledger/ports (nothing freed; is this the run's ledger?)"; fi
  fi
}

count_active() { # sets ACTIVE: dispatched top-level workers in the Run (no subshell: a failing stage must exit the script)
  # A helper a worker started itself (a lead's reviewer) carries `projection.parent.taskId` = its creator's Task and takes
  # no slot: its lead idles meanwhile. A parent Task not in the list (another Run) counts the row as top-level.
  # shellcheck disable=SC2046
  orca_o slots worker-list --environment local --json --full --limit 100 $(run_flag)
  ACTIVE=$(jq -r '[.result.workers[]?.taskId] as $tasks
    | [.result.workers[]? | select(.dispatchStatus == "dispatched")
       | select((.projection.parent.taskId // null) as $p | $p == null or ($tasks | index($p)) == null)] | length' "$TMP/out") ||
    fail slots "unreadable worker-list"
}

drop_line() { tail -n +2 "$ledger/queue" >"$ledger/queue.tmp"; mv "$ledger/queue.tmp" "$ledger/queue"; }
free_port() { [ -z "${1:-}" ] || bash "$DIR/spec.sh" release-port "$1" --ledger "$ledger" >/dev/null 2>&1; return 0; }
park_failed() { printf '%s\t%s\n' "$1" "$2" >>"$ledger/failed-starts"; }

# --- machine budget (#228) ---
# fetch_rows [--run <id>]: append the worker rows (at most 5 pages of 100, newest first) to $TMP/rows.jsonl; SCOPE = the
# list's scope.source. Without --run, Orca lists every Run only for a caller bound to none; a coordinator is bound to its Run.
fetch_rows() {
  local cur="" p=0 args
  while [ $p -lt 5 ]; do
    args=(orchestration worker-list --environment local --json --full --limit 100 "$@")
    [ -z "$cur" ] || args+=(--cursor "$cur")
    orca "${args[@]}" >"$TMP/m.out" 2>"$TMP/m.err" || return 1
    jq -e '.result.workers | type == "array"' "$TMP/m.out" >/dev/null 2>&1 || return 1
    SCOPE=$(jq -r '.result.scope.source // "all"' "$TMP/m.out")
    jq -c '.result.workers[]' "$TMP/m.out" >>"$TMP/rows.jsonl" || return 1
    cur=$(jq -r 'if .result.page.hasMore == true then (.result.page.nextCursor // "") else "" end' "$TMP/m.out")
    [ -n "$cur" ] || return 0
    p=$((p + 1))
  done
}

machine_count() { # sets MACH: dispatched top-level workers of every Run on this machine ("" = unreadable)
  local ids id
  MACH=""; : >"$TMP/rows.jsonl"; SCOPE=all
  fetch_rows || return 1
  if [ "$SCOPE" != all ]; then # bound or scoped to one Run: read the newest 30 Runs one by one
    : >"$TMP/rows.jsonl"
    orca orchestration run-list --environment local --json --full --limit 30 >"$TMP/runs.out" 2>/dev/null || return 1
    ids=$(jq -r '.result.runs[]?.id' "$TMP/runs.out" 2>/dev/null) || return 1
    [ -n "$ids" ] || return 1
    for id in $ids; do fetch_rows --run "$id" || return 1; done
  fi
  MACH=$(jq -s '[.[].taskId // empty] as $tasks
    | [.[] | select(.dispatchStatus == "dispatched")
       | select((.projection.parent.taskId // null) as $p | $p == null or ($tasks | index($p)) == null)] | length' "$TMP/rows.jsonl" 2>/dev/null) || { MACH=""; return 1; }
}

load5() { # the 5-minute load average, numeric ("" = unreadable); LC_ALL=C keeps the decimal point
  LC_ALL=C uptime 2>/dev/null | sed -n 's/.*load averages\{0,1\}: *//p' | tr ',' ' ' | awk '$2 ~ /^[0-9]+(\.[0-9]+)?$/ { print $2; exit }'
}

load_limit() { # the numeric limit of WF_LOAD_MAX ("" = off or unusable; a warning names the latter)
  local n
  case "$WF_LOAD_MAX" in
    0 | off | "") return 0 ;;
    auto)
      n=$(getconf _NPROCESSORS_ONLN 2>/dev/null || true)
      case "$n" in "" | *[!0-9]*) echo "next.sh: budget: CPU count unreadable, WF_LOAD_MAX=auto not applied" >&2; return 0 ;; esac
      awk -v n="$n" 'BEGIN { printf "%g", n * 1.5 }' ;;
    *)
      if printf '%s' "$WF_LOAD_MAX" | grep -Eq '^[0-9]+(\.[0-9]+)?$'; then echo "$WF_LOAD_MAX"
      else echo "next.sh: budget: WF_LOAD_MAX='$WF_LOAD_MAX' is not a number, auto or 0: load not checked" >&2; fi ;;
  esac
}

kill_tree() { local c; for c in $(pgrep -P "$1" 2>/dev/null); do kill_tree "$c"; done; kill "$1" 2>/dev/null; return 0; }
HEAVY_READ=0; HEAVY=0; HEAVY_NAMES=""; HEAVY_STATE=""
heavy_jobs() { # sets HEAVY, HEAVY_NAMES and HEAVY_STATE (declared | none declared | unreadable) from the project's wf_heavy_jobs (#230):
  # one non-blank line per heavy job running now (a build, a booted simulator); a failing or hung hook warns and counts 0
  local secs=${NEXT_HEAVY_SECS:-10} pid i=0 rc=0 k
  HEAVY=0; HEAVY_NAMES=""; HEAVY_STATE="none declared"
  wf_has wf_heavy_jobs || return 0
  case "$secs" in "" | *[!0-9]*) secs=10 ;; esac
  (set +u; wf_heavy_jobs) >"$TMP/heavy.out" &
  pid=$!
  while kill -0 "$pid" 2>/dev/null; do
    if [ $i -ge $((10#$secs * 10)) ]; then
      kill_tree "$pid"; wait "$pid" 2>/dev/null
      HEAVY_STATE="unreadable (timed out after $secs s)"
      echo "next.sh: budget: wf_heavy_jobs timed out after $secs s, heavy jobs not counted" >&2; return 0
    fi
    sleep 0.1; i=$((i + 1))
  done
  wait "$pid" || rc=$?
  if [ $rc != 0 ]; then
    HEAVY_STATE="unreadable (exit $rc)"
    echo "next.sh: budget: wf_heavy_jobs failed (exit $rc), heavy jobs not counted" >&2; return 0
  fi
  sed 's/^[[:space:]]*//; s/[[:space:]]*$//' "$TMP/heavy.out" | grep -v '^$' >"$TMP/heavy.lines"
  HEAVY=$(wc -l <"$TMP/heavy.lines" | tr -d ' ')
  HEAVY_NAMES=$(head -3 "$TMP/heavy.lines" | awk 'NR > 1 { printf ", " } { printf "%s", $0 }')
  [ "$HEAVY" -le 3 ] || HEAVY_NAMES="$HEAVY_NAMES, +$((HEAVY - 3))"
  HEAVY_STATE=declared
}
jobs_word() { if [ "$1" = 1 ]; then echo "heavy job"; else echo "heavy jobs"; fi; }

MACH_READ=0; MACH=""
budget_hold() { # budget_hold <starts launched in this call>: sets HOLD to the reason a task may not start now ("" = go)
  local launched=$1 cap lim l
  HOLD=""
  [ "$ignore" = 0 ] || return 0
  cap=${WF_MACHINE_MAX_WORKERS:-0}
  case "$cap" in "" | *[!0-9]*) echo "next.sh: budget: WF_MACHINE_MAX_WORKERS='$cap' is not a number: cap not applied" >&2; cap=0 ;; esac
  if [ "$((10#$cap))" -gt 0 ]; then
    if [ "$MACH_READ" = 0 ]; then
      MACH_READ=1; machine_count || echo "next.sh: budget: machine worker list unreadable, the cap is not applied" >&2
    fi
    if [ -n "$MACH" ]; then # heavy jobs count only beside a readable worker count: the cap needs both
      [ "$HEAVY_READ" = 1 ] || { HEAVY_READ=1; heavy_jobs; }
      if [ $((MACH + launched + HEAVY)) -ge "$((10#$cap))" ]; then
        if [ "$HEAVY" -gt 0 ]; then
          HOLD="machine $((MACH + launched)) workers + $HEAVY $(jobs_word "$HEAVY") ($HEAVY_NAMES) = $((MACH + launched + HEAVY))/$((10#$cap)) over all Runs (WF_MACHINE_MAX_WORKERS)"
        else HOLD="machine $((MACH + launched))/$((10#$cap)) workers over all Runs (WF_MACHINE_MAX_WORKERS)"; fi
        return 0
      fi
    fi
  fi
  lim=$(load_limit)
  if [ -n "$lim" ]; then
    l=$(load5)
    if [ -z "$l" ]; then echo "next.sh: budget: load unreadable (uptime), not checked" >&2
    elif awk -v a="$l" -v b="$lim" 'BEGIN { exit !(a > b) }'; then
      HOLD="load $l (5-minute average) > $lim (WF_LOAD_MAX=$WF_LOAD_MAX)"
    fi
  fi
  return 0
}

spec_repo() { # spec_repo <spec.sh args>: the repo of the issue: --repo of the queued args, else the run repo ("" = unknown)
  local i j
  for ((i = 1; i < $#; i++)); do [ "${!i}" = --repo ] && { j=$((i + 1)); echo "${!j}"; return 0; }; done
  (cd "$ledger" && wf_repo_slug 2>/dev/null) || wf_repo_slug 2>/dev/null || true
}

dup_task() { # dup_task <issue> [<repo>]: sets DUPINFO to id and status of a non-terminal Task of any Run that names #<issue> (title or spec head)
  # No --run: a Task of another Run counts too (a second coordinator, a repeated push). Issue numbers repeat across repos, so a Task whose
  # spec names only other repos (WF_REPO=<other>) is no match; a spec with no readable WF_REPO=<owner/repo> (or an unknown repo) matches.
  orca_o duplicate task-list --environment local --json --full
  jq -e '.result.tasks | type == "array"' "$TMP/out" >/dev/null 2>&1 || fail duplicate "unreadable task-list"
  DUPINFO=$(jq -r --arg n "$1" --arg repo "${2:-}" '.result.tasks[]? | select((.status // "") as $s | ["completed", "failed", "cancelled"] | index($s) | not)
    | select($repo == "" or ((.spec // "") | ([scan("WF_REPO=([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]*[A-Za-z0-9_])") | .[0] | ascii_downcase]) as $r | ($r | length) == 0 or ($r | index($repo | ascii_downcase)) != null))
    | select(([.task_title // "" | scan("^#[0-9]+(?:\\+#[0-9]+)*") | split("+") | map(ltrimstr("#")) | index($n)] | any(. != null)) or ((.spec // "")[0:60] | test("^ *Issue #" + $n + "([^0-9]|$)"))) | "\(.id) (\(.status))"' "$TMP/out" | head -1)
}

# Worker starts wait for agent readiness (~10 s each), so every start launched in one call runs in the background
# and flush_starts collects them (orchestration guide, references/parallel-start.md). Spec, port and task-create stay serial.
SP=(); ST_TITLE=(); ST_TID=(); ST_PORT=(); ST_SF=(); ST_OUT=(); ST_ERR=(); STARTFAIL=""
flush_starts() {
  local i n=${#SP[@]} rc did again
  [ "$n" -gt 0 ] || return 0
  local -a sp=("${SP[@]}") ti=("${ST_TITLE[@]}") td=("${ST_TID[@]}") po=("${ST_PORT[@]}") sf=("${ST_SF[@]}") ou=("${ST_OUT[@]}") er=("${ST_ERR[@]}")
  SP=(); ST_TITLE=(); ST_TID=(); ST_PORT=(); ST_SF=(); ST_OUT=(); ST_ERR=() # cleared first: fail calls flush_starts again
  for ((i = 0; i < n; i++)); do
    rc=0; wait "${sp[i]}" || rc=$?
    if [ $rc != 0 ]; then
      park_failed "${ti[i]}" "start task=${td[i]}"
      # guide (Orca 1.4.315): only a failure with a `failedStage` may have left state behind; without one the CLI's next step holds (no output proves nothing)
      again="do not rerun blindly"
      [ ! -s "${er[i]}" ] && [ ! -s "${ou[i]}" ] || grep -q failedStage "${er[i]}" "${ou[i]}" || again="no failedStage: do only what the output says; a rerun it asks for is worker-start --task ${td[i]}, not next.sh queue"
      [ -n "$STARTFAIL" ] || STARTFAIL="'${ti[i]}' task ${td[i]} not started (task stays created, port ${po[i]:-none} stays reserved until you checked worker-list; $again): $(head -c 400 "${er[i]}" "${ou[i]}" | tr '\n' ' ')"
      echo "next.sh: stage start failed: '${ti[i]}' task ${td[i]}" >&2
      continue
    fi
    did=$(grep -oE 'ctx_[0-9a-f]+' "${ou[i]}" | head -1)
    echo "started: ${ti[i]} task=${td[i]} dispatch=${did:-?} port=${po[i]:-none} spec=${sf[i]}"
  done
}
finish_starts() { flush_starts; [ -z "$STARTFAIL" ] || fail start "$STARTFAIL"; }

fill() {
  local line title specs starts spec start stage n sf tid p base launched=0 out err t0=$SECONDS
  count_active; base=$ACTIVE
  while [ -s "$ledger/queue" ]; do
    if [ $((base + launched)) -ge "$max" ]; then
      finish_starts; echo "slots: $((base + launched))/$max busy, $(wc -l <"$ledger/queue" | tr -d ' ') queued"; return 0
    fi
    budget_hold "$launched"
    if [ -n "$HOLD" ]; then
      # nothing of this Run running: no worker report will wake the coordinator, so wait here when asked (--wait)
      if [ -n "$wait" ] && [ $((base + launched)) -eq 0 ] && [ $((SECONDS - t0)) -lt "$((10#$wait))" ]; then
        sleep "${NEXT_POLL:-30}"; MACH_READ=0; HEAVY_READ=0; continue
      fi
      finish_starts; echo "held: $HOLD, $(wc -l <"$ledger/queue" | tr -d ' ') queued$([ "$launched" -gt 0 ] || echo ", none started")"
      [ -z "$wait" ] || [ $((base + launched)) -eq 0 ] || echo "next.sh: --wait does not poll while $((base + launched)) worker(s) of this Run run: their report wakes you, then run start again (no wait loop of your own)" >&2
      [ $((base + launched)) -ne 0 ] || NOWAKE=$(printf '%q ' "$DIR/next.sh" start --wait 1800 --ledger "$(cd "$ledger" && pwd)" ${run:+--run "$run"})
      return 0
    fi
    line=$(head -1 "$ledger/queue")
    IFS=$'\t' read -r title specs starts <<<"$line"
    IFS=$'\x1f' read -r -a spec <<<"$specs"; IFS=$'\x1f' read -r -a start <<<"$starts"
    stage=${spec[0]}; n=${spec[1]}
    DUPINFO=""; [ $force = 1 ] || dup_task "$n" "$(spec_repo "${spec[@]}")"
    if [ -n "$DUPINFO" ]; then
      drop_line; park_failed "$title" "duplicate of $DUPINFO"; DUP="$DUP $title"
      echo "next.sh: stage duplicate: '$title' skipped, Task $DUPINFO already names #$n (another coordinator, or a rerun); --force starts it anyway" >&2
      continue
    fi
    sf="$ledger/$n-$stage.spec"; k=1 # a repeated stage never overwrites round 1's spec
    while [ -e "$sf" ]; do k=$((k + 1)); sf="$ledger/$n-$stage-$k.spec"; done
    bash "$DIR/spec.sh" "${spec[@]}" --ledger "$ledger" >"$sf" 2>"$TMP/err"; local rc=$?
    if [ $rc != 0 ]; then rm -f "$sf"; fi # no half-written spec that would use up an index
    if [ $rc = 3 ]; then finish_starts; echo "port: none free, '$title' stays queued"; return 0; fi
    if [ $rc != 0 ]; then
      drop_line; park_failed "$title" "spec"
      fail spec "'$title': spec.sh exit $rc: $(head -c 300 "$TMP/err" | tr '\n' ' ')"
    fi
    p=$(sed -n 's/^PORT=//p' "$sf")
    drop_line
    # Nothing is running yet for this task, so a failed task-create parks it and gives its port back.
    # shellcheck disable=SC2046
    if ! orca orchestration task-create --environment local --spec-file "$sf" --task-title "$title" --json $(run_flag) >"$TMP/out" 2>"$TMP/err"; then
      park_failed "$title" "task-create"; free_port "$p"
      fail task-create "'$title': orca orchestration task-create exited non-zero (port ${p:-none} released): $(head -c 400 "$TMP/err" "$TMP/out" | tr '\n' ' ')"
    fi
    tid=$(grep -oE 'task_[0-9a-f]+' "$TMP/out" | head -1)
    [ -n "$tid" ] || { park_failed "$title" "task-create"; free_port "$p"; fail task-create "'$title': no task id in the reply (port ${p:-none} released)"; }
    out="$TMP/start-$tid.out"; err="$TMP/start-$tid.err"
    # shellcheck disable=SC2046
    orca orchestration worker-start --environment local --task "$tid" "${start[@]}" --json $(run_flag) >"$out" 2>"$err" &
    SP+=($!); ST_TITLE+=("$title"); ST_TID+=("$tid"); ST_PORT+=("$p"); ST_SF+=("$sf"); ST_OUT+=("$out"); ST_ERR+=("$err")
    launched=$((launched + 1))
  done
  finish_starts
  echo "queue: empty, nothing more to start"
}

if [ "$cmd" = budget ]; then # read-only: what a start would see now; touches no queue, ledger or Task
  ignore=0; cap=${WF_MACHINE_MAX_WORKERS:-0}
  case "$cap" in "" | *[!0-9]*) cap=0 ;; esac
  MACH_READ=1; machine_count 2>/dev/null || MACH=""
  echo "workers: ${MACH:-unreadable}$([ -z "$MACH" ] || echo " (all Runs)")"
  HEAVY_READ=1; heavy_jobs
  case "$HEAVY_STATE" in declared) echo "heavy: $HEAVY${HEAVY_NAMES:+ ($HEAVY_NAMES)}" ;; *) echo "heavy: $HEAVY_STATE" ;; esac
  if [ "$((10#$cap))" = 0 ]; then echo "cap: off"
  elif [ -z "$MACH" ]; then echo "cap: not applied (worker list unreadable)"
  else echo "cap: $((MACH + HEAVY))/$((10#$cap))"; fi
  lim=$(load_limit 2>/dev/null); l=$(load5)
  if [ -z "$lim" ]; then echo "load: off"; else echo "load: ${l:-unreadable} / $lim"; fi
  budget_hold 0 2>/dev/null
  if [ -n "$HOLD" ]; then echo "budget: held: $HOLD"; else echo "budget: free"; fi
  exit 0
fi
[ "$cmd" = settle ] && settle
fill
endturn
[ -z "$DUP" ] || exit 1
exit 0
