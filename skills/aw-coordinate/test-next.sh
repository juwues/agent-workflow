#!/usr/bin/env bash
# Tests for next.sh with a stubbed `orca` and `gh` (offline). Run: bash skills/aw-coordinate/test-next.sh
set -u
DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export WF_GLOBAL_SETTINGS="$T/no-global-settings.sh" # never the real ~/.claude settings
export WF_PROTO_DIR="$T/proto-serve" # never the real prototype-server registry
mkdir -p "$T/bin" "$T/repo/.claude" "$T/ledger"; git -C "$T/repo" init -q
cat >"$T/bin/gh" <<'EOF2'
#!/usr/bin/env bash
case "$*" in "issue view"*) echo "Some issue" ;; *) exit 1 ;; esac
EOF2
# Stub orca: logs every call to $T/calls; behaviour from files in $T/state (dispatch_status, active, fail_start).
cat >"$T/bin/orca" <<'EOF2'
#!/usr/bin/env bash
S=$STUB_STATE
echo "$*" >>"$S/calls"
[ "$1" = orchestration ] || exit 1
case "$2" in
  worker-show) echo "{\"ok\":true,\"result\":{\"dispatch\":{\"id\":\"ctx_aaa111\",\"status\":\"$(cat "$S/dispatch_status")\"}}}" ;;
  worker-release) echo '{"ok":true,"result":{"releaseState":"released"}}' ;;
  worker-list)
    run=""; cur=""; a=("$@")
    for ((i = 0; i < ${#a[@]}; i++)); do case "${a[i]}" in --run) run=${a[i+1]} ;; --cursor) cur=${a[i+1]} ;; esac; done
    [ ! -f "$S/fail_machine" ] || [ -n "$run" ] || { echo "list boom" >&2; exit 1; }
    own() { # this Run's rows: completed, dispatched top-level, helpers of task_w0, one whose parent is in no list
      n=$(cat "$S/active"); printf '{"dispatchId":"ctx_old","dispatchStatus":"completed"}'
      for ((i = 0; i < n; i++)); do printf ',{"dispatchId":"ctx_w%s","taskId":"task_w%s","dispatchStatus":"dispatched","projection":{"parent":null}}' "$i" "$i"; done
      h=0; [ -f "$S/helpers" ] && h=$(cat "$S/helpers")
      for ((i = 0; i < h; i++)); do printf ',{"dispatchId":"ctx_h%s","taskId":"task_h%s","dispatchStatus":"dispatched","projection":{"parent":{"taskId":"task_w0"}}}' "$i" "$i"; done
      [ -f "$S/foreign" ] && printf ',{"dispatchId":"ctx_f","taskId":"task_f","dispatchStatus":"dispatched","projection":{"parent":{"taskId":"task_elsewhere"}}}'
    }
    others() { # dispatched top-level workers of another Run, plus a helper of the first one
      n=0; [ -f "$S/others" ] && n=$(cat "$S/others")
      for ((i = 0; i < n; i++)); do printf '{"dispatchId":"ctx_o%s","taskId":"task_o%s","runId":"run_y","dispatchStatus":"dispatched","projection":{"parent":null}},' "$i" "$i"; done
      [ "$n" = 0 ] || printf '{"dispatchId":"ctx_oh","taskId":"task_oh","runId":"run_y","dispatchStatus":"dispatched","projection":{"parent":{"taskId":"task_o0"}}},'
      printf '{"dispatchId":"ctx_oc","runId":"run_y","dispatchStatus":"completed"}'
    }
    more=false; next=null
    if [ "$run" = run_y ]; then src='{"run":"run_y","source":"flag"}'; rows=$(others)
    elif [ -n "$run" ]; then src="{\"run\":\"$run\",\"source\":\"flag\"}"; rows=$(own)
    elif [ -f "$S/bound" ]; then src='{"run":"run_x","source":"bound"}'; rows=$(own)
    elif [ -f "$S/paged" ] && [ -z "$cur" ]; then src='{"source":"all"}'; rows=$(own); more=true; next='"c2"'
    elif [ -f "$S/paged" ]; then src='{"source":"all"}'; rows=$(others)
    else src='{"source":"all"}'; rows="$(own),$(others)"; fi
    printf '{"ok":true,"result":{"scope":%s,"page":{"hasMore":%s,"nextCursor":%s},"workers":[%s]}}\n' "$src" "$more" "$next" "$rows" ;;
  run-list)
    echo "run-list" >>"$S/runlist_calls"
    echo '{"ok":true,"result":{"runs":[{"id":"run_x"},{"id":"run_y"}],"nextCursor":null}}' ;;
  task-list) if [ -f "$S/tasks" ]; then cat "$S/tasks"; else echo '{"ok":true,"result":{"tasks":[]}}'; fi ;;
  task-create)
    if [ -f "$S/fail_create" ]; then echo "create boom" >&2; exit 1; fi
    echo '{"ok":true,"result":{"task":{"id":"task_0123456789ab"}}}' ;;
  worker-start)
    if [ -f "$S/fail_silent" ]; then exit 1; fi
    if [ -f "$S/fail_restarting" ]; then echo '{"ok":false,"error":{"code":"runtime_unavailable"}}'; exit 1; fi
    if [ -f "$S/fail_start" ]; then echo "boom" >&2; echo '{"ok":false,"failedStage":"launch"}'; exit 1; fi
    echo '{"ok":true,"result":{"dispatchId":"ctx_beef00112233"}}' ;;
  *) exit 1 ;;
esac
EOF2
# Stub uptime: the 5-minute average from $STUB_STATE/load5 (default 0.50), in the macOS or (uptime_linux) Linux format.
cat >"$T/bin/uptime" <<'EOF2'
#!/usr/bin/env bash
l=0.50; [ -f "$STUB_STATE/load5" ] && l=$(cat "$STUB_STATE/load5")
if [ -f "$STUB_STATE/uptime_linux" ]; then echo " 17:06:01 up 16 days,  5:24,  6 users,  load average: 1.00, $l, 2.00"
elif [ -f "$STUB_STATE/uptime_broken" ]; then echo "no load here"
else echo "17:06  up 16 days,  5:24, 6 users, load averages: 1.00 $l 2.00"; fi
EOF2
cat >"$T/bin/getconf" <<'EOF2'
#!/usr/bin/env bash
if [ "${1:-}" = _NPROCESSORS_ONLN ]; then cat "$STUB_STATE/ncpu" 2>/dev/null || echo 4; else exec /usr/bin/getconf "$@"; fi
EOF2
chmod +x "$T/bin/gh" "$T/bin/orca" "$T/bin/uptime" "$T/bin/getconf"
export PATH="$T/bin:$PATH" STUB_STATE="$T/state"; mkdir -p "$T/state"
cd "$T/repo" || exit 1
echo 'WF_PORTS=39201-39202' >.claude/issue-workflow.sh

fail=0; n=0
check() { n=$((n + 1)); if eval "$2"; then :; else fail=$((fail + 1)); echo "FAIL [$1]"; fi; }
reset() { : >"$T/state/calls"; rm -f "$T/state/fail_restarting" "$T/state/fail_silent" "$T/state/heavy" "$T/state/heavy_runs" "$T/state/fail_start" "$T/state/fail_create" "$T/state/tasks" "$T/state/helpers" "$T/state/foreign" "$T/state/others" "$T/state/bound" "$T/state/paged" "$T/state/fail_machine" "$T/state/load5" "$T/state/uptime_linux" "$T/state/uptime_broken" "$T/state/ncpu" "$T/state/runlist_calls"; echo 'WF_PORTS=39201-39202' >"$T/repo/.claude/issue-workflow.sh"; echo completed >"$T/state/dispatch_status"; echo 0 >"$T/state/active"; rm -rf "$T/ledger"; mkdir -p "$T/ledger"; }
NEXT() { bash "$DIR/next.sh" "$@"; }
q() { NEXT queue --ledger "$T/ledger" "$@" >/dev/null; }

# happy path: settle one worker, port freed, next task started (a legacy --delivery is ignored)
reset
echo "39201 #4 lead" >"$T/ledger/ports"
q "#7 lead" lead 7 --tier Standard -- --agent claude --model sonnet --effort high --worktree new-top-level --name fix-7-x
out=$(NEXT settle --dispatch ctx_aaa111 --delivery d1 --port 39201 --ledger "$T/ledger" --run run_x 2>"$T/err"); rc=$?
calls=$(cat "$T/state/calls")
check "happy: exit 0" '[ $rc = 0 ]'
check "happy: order proof, release, slots, machine budget, duplicate guard, create, start (no ack)" '[ "$(printf "%s\n" "$calls" | awk "{print \$2}" | tr "\n" " ")" = "worker-show worker-release worker-list worker-list task-list task-create worker-start " ]'
check "happy: release passes dispatch" 'printf "%s" "$calls" | grep -q "^orchestration worker-release --dispatch ctx_aaa111"'
check "happy: port 39201 released, next task got a port" '! grep -q "^39201 #4" "$T/ledger/ports" && grep -q "#7 lead" "$T/ledger/ports"'
check "happy: no check call (V3: no ack, no waiter)" '! printf "%s" "$calls" | grep -q "^orchestration check"'
check "happy: worker-start gets task and args" 'printf "%s" "$calls" | grep -q "^orchestration worker-start --environment local --task task_0123456789ab --agent claude --model sonnet --effort high --worktree new-top-level --name fix-7-x --json --run run_x"'
check "happy: spec file written with PORT line" 'grep -q "^PORT=" "$T/ledger/7-lead.spec"'
check "happy: started line" 'printf "%s" "$out" | grep -q "^started: #7 lead task=task_0123456789ab dispatch=ctx_beef00112233 port=39201"'
check "happy: end-turn line last" 'printf "%s\n" "$out" | tail -1 | grep -q "^next: end your turn"'
check "happy: queue drained" '[ ! -s "$T/ledger/queue" ]'

# failed start: loud, named stage, recorded, not retried, end-turn line still printed
reset
q "#8 lead" lead 8 -- --agent claude
q "#9 lead" lead 9 -- --agent claude
touch "$T/state/fail_start"
out=$(NEXT settle --dispatch ctx_aaa111 --ledger "$T/ledger" 2>"$T/err"); rc=$?
check "failed start: exit 1" '[ $rc = 1 ]'
check "failed start: names the stage" 'grep -q "stage start failed" "$T/err" && grep -q "#8 lead" "$T/err"'
check "failed start: end-turn line still printed" 'printf "%s" "$out" | grep -q "^next: end your turn"'
check "failed start: recorded" 'grep -q "#8 lead" "$T/ledger/failed-starts"'
check "failed start: parallel launch, every launched start attempted and parked, none left queued" '[ "$(grep -c "^orchestration worker-start" "$T/state/calls")" = 2 ] && grep -q "#8 lead" "$T/ledger/failed-starts" && grep -q "#9 lead" "$T/ledger/failed-starts" && [ ! -s "$T/ledger/queue" ]'

# one start each (the stub's task id is fixed, so two starts would share an output file): a failedStage, or no output at all
for how in fail_start fail_silent; do
  reset
  q "#8 lead" lead 8 -- --agent claude
  touch "$T/state/$how"
  NEXT settle --dispatch ctx_aaa111 --ledger "$T/ledger" >/dev/null 2>"$T/err"
  check "$how: no blind rerun" 'grep -q "do not rerun blindly" "$T/err"'
done
# failed start without a failedStage (Orca restarting): the CLI's next step holds, not "never rerun"
reset
q "#8 lead" lead 8 -- --agent claude
touch "$T/state/fail_restarting"
NEXT settle --dispatch ctx_aaa111 --ledger "$T/ledger" >/dev/null 2>"$T/err"; rc=$?
check "start fails without a failedStage: exit 1, points to the CLI's next step" '[ $rc = 1 ] && grep -q "no failedStage" "$T/err" && ! grep -q "rerun blindly" "$T/err"'

# failed task-create: recorded in failed-starts, port released, next task untouched, end-turn line printed
reset
q "#8 lead" lead 8 -- --agent claude
q "#9 lead" lead 9 -- --agent claude
touch "$T/state/fail_create"
out=$(NEXT settle --dispatch ctx_aaa111 --ledger "$T/ledger" 2>"$T/err"); rc=$?
check "failed create: exit 1, stage task-create named" '[ $rc = 1 ] && grep -q "stage task-create failed" "$T/err" && grep -q "#8 lead" "$T/err"'
check "failed create: recorded in failed-starts" 'grep -q "^#8 lead.*task-create" "$T/ledger/failed-starts"'
check "failed create: port released" '! grep -q "#8 lead" "$T/ledger/ports"'
check "failed create: no worker-start, next task untouched" '! grep -q "worker-start" "$T/state/calls" && grep -q "^#9 lead" "$T/ledger/queue" && ! grep -q "^#8" "$T/ledger/queue"'
check "failed create: end-turn line still printed" 'printf "%s" "$out" | grep -q "^next: end your turn"'

# spec.sh args with spaces survive queue -> fill as an array
reset
q "#7 lead" lead 7 --tier "Fix - 3 mediums" -- --agent claude --name "a b"
out=$(NEXT start --ledger "$T/ledger" 2>"$T/err"); rc=$?
check "spaced args: exit 0, started" '[ $rc = 0 ] && printf "%s" "$out" | grep -q "^started: #7 lead"'
check "spaced args: tier reaches the spec" 'grep -q "Fix - 3 mediums" "$T/ledger/7-lead.spec"'
check "spaced args: worker-start arg kept whole" 'grep -q -- "--agent claude --name a b --json" "$T/state/calls"'
NEXT queue --ledger "$T/ledger" "#8 lead" lead 8 --tier "a	b" >/dev/null 2>&1; rc=$?
check "queue rejects a tab in an arg (exit 64, not queued)" '[ $rc = 64 ] && [ ! -s "$T/ledger/queue" ]'

# #146: a port without a reservation is said so (wrong ledger visible); a ledger dir that does not exist is refused, not created
reset
out=$(NEXT settle --dispatch ctx_aaa111 --port 39201 --ledger "$T/ledger" 2>"$T/err"); rc=$?
check "settle: unreserved port is named, not reported freed" '[ $rc = 0 ] && printf "%s" "$out" | grep -q "no reservation for 39201" && ! printf "%s" "$out" | grep -q "port freed"'
rm -rf "$T/state/calls"; : >"$T/state/calls"
out=$(NEXT settle --dispatch ctx_aaa111 --port 39201 --ledger "$T/ghost" 2>&1); rc=$?
check "settle: missing ledger dir exits 64, creates nothing, calls no orca" '[ $rc = 64 ] && [ ! -e "$T/ghost" ] && [ ! -s "$T/state/calls" ]'

# not settled: nothing released, exit 2
reset
echo dispatched >"$T/state/dispatch_status"
q "#7 lead" lead 7 -- --agent claude
out=$(NEXT settle --dispatch ctx_aaa111 --delivery d1 --ledger "$T/ledger" 2>"$T/err"); rc=$?
check "unsettled: exit 2" '[ $rc = 2 ]'
check "unsettled: stage proof named" 'grep -q "stage proof failed" "$T/err"'
check "unsettled: no release or start" '! grep -qE "worker-release|--ack|worker-start" "$T/state/calls"'
check "unsettled: task stays queued" '[ -s "$T/ledger/queue" ]'

# slots full: settled and released, nothing started, task stays queued
reset
echo 3 >"$T/state/active"
q "#7 lead" lead 7 -- --agent claude
out=$(NEXT settle --dispatch ctx_aaa111 --ledger "$T/ledger" --max 3 2>&1); rc=$?
check "slots full: exit 0, released, not started" '[ $rc = 0 ] && grep -q "^orchestration worker-release" "$T/state/calls" && ! grep -q "worker-start" "$T/state/calls" && printf "%s" "$out" | grep -q "slots: 3/3 busy, 1 queued"'

# a lead's helpers take no slot; a row whose parent Task is not in the Run's list counts
reset
echo 2 >"$T/state/active"; echo 2 >"$T/state/helpers"
q "#7 lead" lead 7 -- --agent claude
out=$(NEXT start --ledger "$T/ledger" --max 3 2>&1); rc=$?
check "helpers take no slot: 2 leads + 2 helpers of max 3 start one" '[ $rc = 0 ] && grep -q "worker-start" "$T/state/calls"'
reset
echo 2 >"$T/state/active"; echo 1 >"$T/state/helpers"; : >"$T/state/foreign"
q "#7 lead" lead 7 -- --agent claude
out=$(NEXT start --ledger "$T/ledger" --max 3 2>&1); rc=$?
check "parent outside the list: counted, slots full" '[ $rc = 0 ] && ! grep -q "worker-start" "$T/state/calls" && printf "%s" "$out" | grep -q "slots: 3/3 busy"'

# no free port: task stays queued, exit 0
reset
printf '39201 #1 lead\n39202 #2 lead\n' >"$T/ledger/ports"
q "#7 lead" lead 7 -- --agent claude
out=$(NEXT start --ledger "$T/ledger" 2>&1); rc=$?
check "no port: exit 0, stays queued, nothing created" '[ $rc = 0 ] && [ -s "$T/ledger/queue" ] && ! grep -q "task-create" "$T/state/calls" && printf "%s" "$out" | grep -q "port: none free"'

# #11 item 1: a non-terminal Task of the Run that names the issue blocks a second start
reset
tasks() { printf '{"ok":true,"result":{"tasks":[%s]}}' "$1" >"$T/state/tasks"; }
q "#7 lead" lead 7 -- --agent claude
q "#8 lead" lead 8 -- --agent claude
tasks '{"id":"task_other","task_title":"build 7 (other session)","status":"dispatched","spec":"Issue #7: Fix. Stage: lead."},{"id":"task_x","task_title":"#70 lead","status":"dispatched","spec":"Issue #70: y"}'
out=$(NEXT start --ledger "$T/ledger" 2>"$T/err"); rc=$?
check "duplicate: exit 1, names Task and --force" '[ $rc = 1 ] && grep -q "stage duplicate" "$T/err" && grep -q "task_other (dispatched)" "$T/err" && grep -q -- "--force" "$T/err"'
check "duplicate: #7 not created or started, #8 (and #70 is no match) goes on" '[ "$(grep -c "^orchestration task-create" "$T/state/calls")" = 1 ] && grep -q "^started: #8 lead" <<<"$out"'
check "duplicate: recorded, no port held, queue drained" 'grep -q "^#7 lead.*duplicate of task_other" "$T/ledger/failed-starts" && ! grep -q "#7 lead" "$T/ledger/ports" && [ ! -s "$T/ledger/queue" ]'
check "duplicate: end-turn line still printed" 'printf "%s" "$out" | grep -q "^next: end your turn"'
reset; tasks '{"id":"task_f","task_title":"#8 lead (follow-up to #7)","status":"dispatched","spec":"x"},{"id":"task_b","task_title":"#3+#7 lead (batch)","status":"dispatched","spec":"x"}'
q "#7 lead" lead 7 -- --agent claude
out=$(NEXT start --ledger "$T/ledger" 2>"$T/err"); rc=$?
check "a batch title #3+#7 blocks #7, the follow-up title does not" '[ $rc = 1 ] && grep -q "task_b" "$T/err" && ! grep -q "task_f" "$T/err"'
reset; tasks '{"id":"task_dep","task_title":"#8 lead","status":"dispatched","spec":"Issue #8: depends on #7 and #17."}'
q "#7 lead" lead 7 -- --agent claude
out=$(NEXT start --ledger "$T/ledger" 2>&1); rc=$?
check "a Task that only mentions #7 in its spec text does not block #7" '[ $rc = 0 ] && printf "%s" "$out" | grep -q "^started: #7 lead"'
NEXT watch --dispatch ctx_aaa111 --interval abc >/dev/null 2>&1; rc=$?; check "watch rejects a non-numeric interval (64)" '[ $rc = 64 ]'
reset; tasks '{"id":"task_old","task_title":"#7 lead","status":"completed","spec":"Issue #7: Fix."}'
q "#7 lead" lead 7 -- --agent claude
out=$(NEXT start --ledger "$T/ledger" 2>&1); rc=$?
check "terminal Task of the same issue does not block (retry)" '[ $rc = 0 ] && printf "%s" "$out" | grep -q "^started: #7 lead"'
reset; tasks '{"id":"task_live","task_title":"#7 lead","status":"dispatched","spec":""}'
q "#7 lead" lead 7 -- --agent claude
out=$(NEXT start --ledger "$T/ledger" --force 2>&1); rc=$?
check "--force starts anyway" '[ $rc = 0 ] && printf "%s" "$out" | grep -q "^started: #7 lead"'
reset; echo 'not json' >"$T/state/tasks"
q "#7 lead" lead 7 -- --agent claude
NEXT start --ledger "$T/ledger" >/dev/null 2>"$T/err"; rc=$?
check "unreadable task-list fails closed, nothing created" '[ $rc = 1 ] && grep -q "stage duplicate failed" "$T/err" && ! grep -q "task-create" "$T/state/calls"'

# #189: the guard sees the Tasks of every Run of the repo (a repeated `tandem push ... start`, a second coordinator)
reset; tasks '{"id":"task_run1","task_title":"#7 lead","status":"dispatched","spec":"Issue #7: Fix.\nConstraints: WF_REPO=acme/app ~/x/decide.sh record 7 <file>"}'
q "#7 lead" lead 7 -- --agent claude
out=$(WF_REPO=acme/app NEXT start --ledger "$T/ledger" --run run_two 2>"$T/err"); rc=$?
check "cross-Run: a Task listed for another Run blocks the issue" '[ $rc = 1 ] && grep -q "task_run1 (dispatched)" "$T/err" && ! grep -q "task-create" "$T/state/calls"'
check "cross-Run: task-list is asked without --run" 'grep -q "^orchestration task-list" "$T/state/calls" && ! grep "^orchestration task-list" "$T/state/calls" | grep -q -- "--run"'
reset; tasks '{"id":"task_run1","task_title":"#7 lead","status":"dispatched","spec":"Issue #7: Fix. WF_REPO=acme/other ~/x/decide.sh log 7"}'
q "#7 lead" lead 7 -- --agent claude
out=$(WF_REPO=acme/app NEXT start --ledger "$T/ledger" --run run_two 2>&1); rc=$?
check "cross-Run: a Task of another repo's #7 does not block" '[ $rc = 0 ] && printf "%s" "$out" | grep -q "^started: #7 lead"'
reset; tasks '{"id":"task_run1","task_title":"#7 lead","status":"dispatched","spec":"Issue #7: Fix. WF_REPO=acme/other ~/x/decide.sh log 7"}'
q "#7 lead" lead 7 --repo acme/other -- --agent claude
out=$(WF_REPO=acme/app NEXT start --ledger "$T/ledger" --run run_two 2>"$T/err"); rc=$?
check "cross-Run: --repo of the queued args is the repo compared" '[ $rc = 1 ] && grep -q "task_run1" "$T/err"'
reset; tasks '{"id":"task_a","task_title":"#7 lead","status":"dispatched","spec":"Issue #7: Fix.\nexport WF_REPO=Acme/App;"}'
q "#7 lead" lead 7 -- --agent claude
WF_REPO=acme/app NEXT start --ledger "$T/ledger" --run run_two >/dev/null 2>"$T/err"; rc=$?
check "cross-Run: the slug ends at ; or end of line and compares case-insensitively" '[ $rc = 1 ] && grep -q "task_a" "$T/err"'
reset; tasks '{"id":"task_q","task_title":"#7 lead","status":"dispatched","spec":"Issue #7: Fix. WF_REPO=\"acme/app\" and WF_REPO=$REPO."}'
q "#7 lead" lead 7 -- --agent claude
WF_REPO=acme/app NEXT start --ledger "$T/ledger" --run run_two >/dev/null 2>"$T/err"; rc=$?
check "cross-Run: an unreadable WF_REPO= value blocks (fail closed)" '[ $rc = 1 ] && grep -q "task_q" "$T/err"'
reset; tasks '{"id":"task_b","task_title":"#7 lead","status":"dispatched","spec":"Issue #7: Fix. WF_REPO=acme/app-2 x"}'
q "#7 lead" lead 7 -- --agent claude
out=$(WF_REPO=acme/app NEXT start --ledger "$T/ledger" --run run_two 2>&1); rc=$?
check "cross-Run: acme/app-2 is not acme/app" '[ $rc = 0 ] && printf "%s" "$out" | grep -q "^started: #7 lead"'
reset; tasks '{"id":"task_run1","task_title":"#7 lead","status":"dispatched","spec":"Issue #7: Fix. No repo named."}'
q "#7 lead" lead 7 -- --agent claude
NEXT start --ledger "$T/ledger" --run run_two >/dev/null 2>"$T/err"; rc=$?
WF_REPO=acme/app NEXT start --ledger "$T/ledger" --run run_two >/dev/null 2>"$T/err"; rc2=$?
check "cross-Run: a spec without WF_REPO= blocks (fail closed)" '[ $rc = 1 ] && [ $rc2 = 0 ] && ! grep -q "task-create" "$T/state/calls"'

# #190: a repeated stage keeps round 1's spec; no start receipt is written (worker-show has model and effort)
reset
q "#7 design" design 7 --no-port -- --agent claude
NEXT start --ledger "$T/ledger" >/dev/null 2>&1
check "round 1: plain name, no receipt" '[ -s "$T/ledger/7-design.spec" ] && [ ! -e "$T/ledger/7-design.receipt.json" ]'
echo round1-marker >>"$T/ledger/7-design.spec"
sum1=$(cksum <"$T/ledger/7-design.spec")
q "#7 design" design 7 --no-port -- --agent claude
out=$(NEXT start --ledger "$T/ledger" 2>&1)
check "round 2: -2 files, started line names the new spec" '[ -s "$T/ledger/7-design-2.spec" ] && printf "%s" "$out" | grep -q "spec=.*/7-design-2.spec"'
q "#7 design" design 7 --no-port -- --agent claude
NEXT start --ledger "$T/ledger" >/dev/null 2>&1
check "round 3: -3 files; round 1 is byte-identical" '[ -s "$T/ledger/7-design-3.spec" ] && [ "$(cksum <"$T/ledger/7-design.spec")" = "$sum1" ] && ! ls "$T/ledger/"*.receipt.json >/dev/null 2>&1'
reset
q "#7 lead" lead 7 -- --agent claude
touch "$T/state/fail_start"; NEXT start --ledger "$T/ledger" >/dev/null 2>&1; rm -f "$T/state/fail_start"
q "#7 lead" lead 7 -- --agent claude
NEXT start --ledger "$T/ledger" >/dev/null 2>&1
check "a failed start keeps its spec: the retry takes -2, nothing is overwritten" '[ -s "$T/ledger/7-lead.spec" ] && [ -s "$T/ledger/7-lead-2.spec" ]'
reset; echo "39201 #1 lead" >"$T/ledger/ports"; echo "39202 #2 lead" >>"$T/ledger/ports"
q "#7 lead" lead 7 -- --agent claude
NEXT start --ledger "$T/ledger" >/dev/null 2>&1
check "a spec.sh failure (no port) leaves no empty spec file behind" '[ ! -e "$T/ledger/7-lead.spec" ]'

# a stage that renames or resets its branch never runs in the main checkout (--worktree current)
for st in lead design sprint harden; do
  : >"$T/ledger/queue"
  NEXT queue --ledger "$T/ledger" "#7 $st" "$st" 7 -- --agent claude --worktree current >/dev/null 2>"$T/err"; rc=$?
  check "queue refuses $st with --worktree current" '[ $rc = 64 ] && grep -qF "never runs with --worktree current" "$T/err" && [ ! -s "$T/ledger/queue" ]'
done
NEXT queue --ledger "$T/ledger" "#7 review" review 7 --pr 9 -- --agent claude --worktree current >/dev/null 2>&1; rc=$?
check "queue keeps --worktree current for a review" '[ $rc = 0 ]'
: >"$T/ledger/queue"
# #177: a design round never gets a worker-owned new worktree (Orca removes it with the worker, the preview with it)
for wa in "--worktree new-top-level" "--worktree new-child" "--worktree=new-top-level" "--worktree=new-child"; do
  : >"$T/ledger/queue"
  # shellcheck disable=SC2086 # the two-word form splits on purpose
  NEXT queue --ledger "$T/ledger" "#7 design" design 7 -- --agent claude $wa --name proto-7-x >/dev/null 2>"$T/err"; rc=$?
  check "queue refuses design with $wa, names orca worktree create" '[ $rc = 64 ] && grep -qF "orca worktree create" "$T/err" && [ ! -s "$T/ledger/queue" ]'
done
NEXT queue --ledger "$T/ledger" "#7 design" design 7 -- --agent claude --worktree current >/dev/null 2>"$T/err"
check "design with --worktree current points to orca worktree create" 'grep -qF "orca worktree create" "$T/err"'
: >"$T/ledger/queue"
NEXT queue --ledger "$T/ledger" "#7 design" design 7 -- --agent claude --worktree path:/x/proto-7-x >/dev/null 2>&1; rc=$?
check "queue takes design on a path: worktree" '[ $rc = 0 ] && grep -q "path:/x/proto-7-x" "$T/ledger/queue"'
: >"$T/ledger/queue"
NEXT queue --ledger "$T/ledger" "#7 lead" lead 7 -- --agent claude --worktree new-top-level --name fix-7-x >/dev/null 2>&1; rc=$?
check "queue keeps new-top-level for a lead" '[ $rc = 0 ]'
: >"$T/ledger/queue"
# #11 item 3: a missing --extra file is refused at queue time
reset
NEXT queue --ledger "$T/ledger" "#7 lead" lead 7 --extra "$T/nope.md" >/dev/null 2>"$T/err"; rc=$?
check "queue rejects a missing --extra file" '[ $rc = 64 ] && grep -q "not readable" "$T/err" && [ ! -s "$T/ledger/queue" ]'
echo notes >"$T/notes.md"
NEXT queue --ledger "$T/ledger" "#7 lead" lead 7 --extra "$T/notes.md" >/dev/null 2>&1; rc=$?
check "queue accepts a readable --extra file" '[ $rc = 0 ] && [ -s "$T/ledger/queue" ]'

# #11 item 2: watch polls worker-show, never takes mail
reset; echo dispatched >"$T/state/dispatch_status"
out=$(NEXT watch --dispatch ctx_aaa111 --interval 0 --max-secs 1 2>&1); rc=$?
check "watch: unchanged after --max-secs exits 2" '[ $rc = 2 ] && printf "%s" "$out" | grep -q "^unchanged: ctx_aaa111"'
check "watch: reads worker-show only (no check)" 'grep -q "^orchestration worker-show" "$T/state/calls" && ! grep -q "^orchestration check" "$T/state/calls"'
echo completed >"$T/state/dispatch_status"
out=$(NEXT watch --dispatch ctx_aaa111 --interval 0 2>&1); rc=$?
check "watch: already settled reports at once" '[ $rc = 0 ] && [ "$out" = "changed: ctx_aaa111 completed" ]'
# a change between polls: the stub flips the status after the first call
echo dispatched >"$T/state/dispatch_status"
# (a rename, not a rewrite in place: the poll at the same second must never read the file truncated and empty)
( sleep 1; echo failed >"$T/state/dispatch_status.new"; mv "$T/state/dispatch_status.new" "$T/state/dispatch_status" ) &
out=$(NEXT watch --dispatch ctx_aaa111 --interval 1 --max-secs 20 2>&1); rc=$?; wait
check "watch: a status change exits 0" '[ $rc = 0 ] && [ "$out" = "changed: ctx_aaa111 failed" ]'
NEXT watch >/dev/null 2>&1; rc=$?; check "watch without --dispatch exits 64" '[ $rc = 64 ]'

# #228: the machine worker budget. A hold leaves the task queued (exit 0, `held:` line); the Run's own slots are unchanged.
cfg() { echo "$1" >>"$T/repo/.claude/issue-workflow.sh"; }
started() { grep -q "worker-start" "$T/state/calls"; }
# machine cap: workers of another Run count, a helper does not, the starts of this call count
reset; cfg WF_MACHINE_MAX_WORKERS=6
echo 2 >"$T/state/active"; echo 4 >"$T/state/others"
q "#7 lead" lead 7 -- --agent claude
out=$(NEXT start --ledger "$T/ledger" --run run_x 2>&1); rc=$?
check "cap: 2 own + 4 of another Run = 6/6 holds, queue kept, exit 0" '[ $rc = 0 ] && ! started && [ -s "$T/ledger/queue" ] && printf "%s" "$out" | grep -q "^held: machine 6/6 workers"'
check "cap: nothing created for the held task" '! grep -q "task-create" "$T/state/calls"'
echo 3 >"$T/state/others"
out=$(NEXT start --ledger "$T/ledger" --run run_x 2>&1); rc=$?
check "cap: helpers of any Run take no slot (2 + 3 top-level + 2 helpers = 5/6 starts)" '[ $rc = 0 ] && started && printf "%s" "$out" | grep -q "^started: #7 lead"'
reset; cfg WF_MACHINE_MAX_WORKERS=6
echo 2 >"$T/state/active"; echo 3 >"$T/state/others"
q "#7 lead" lead 7 -- --agent claude; q "#8 lead" lead 8 -- --agent claude; q "#9 lead" lead 9 -- --agent claude
out=$(NEXT start --ledger "$T/ledger" --run run_x --max 9 2>&1)
check "cap: starts of this call count (5 running, cap 6, 3 queued: one starts, two stay)" '[ "$(grep -c "^orchestration worker-start" "$T/state/calls")" = 1 ] && [ "$(wc -l <"$T/ledger/queue" | tr -d " ")" = 2 ] && printf "%s" "$out" | grep -q "^held: machine 6/6"'
reset; cfg WF_MACHINE_MAX_WORKERS=0; echo 2 >"$T/state/active"; echo 9 >"$T/state/others"
q "#7 lead" lead 7 -- --agent claude
out=$(NEXT start --ledger "$T/ledger" --run run_x 2>&1)
check "cap: WF_MACHINE_MAX_WORKERS=0 turns the cap off" 'started'
reset; echo 2 >"$T/state/active"; echo 3 >"$T/state/others"
q "#7 lead" lead 7 -- --agent claude
out=$(NEXT start --ledger "$T/ledger" --run run_x 2>&1)
check "cap: the default is 6 (5 running starts)" 'started'
echo 4 >"$T/state/others"; reset_q() { : >"$T/ledger/queue"; : >"$T/state/calls"; }; reset_q
q "#7 lead" lead 7 -- --agent claude
out=$(NEXT start --ledger "$T/ledger" --run run_x 2>&1)
check "cap: the default is 6 (6 running holds)" '! started && printf "%s" "$out" | grep -q "^held: machine 6/6"'
# the budget is per call: --ignore-budget starts anyway
out=$(NEXT start --ledger "$T/ledger" --run run_x --ignore-budget 2>&1)
check "--ignore-budget starts a held task" 'started && printf "%s" "$out" | grep -q "^started: #7 lead"'
# existing slots still win and are unchanged: own slots full
reset; echo 3 >"$T/state/active"; q "#7 lead" lead 7 -- --agent claude
out=$(NEXT start --ledger "$T/ledger" --run run_x 2>&1)
check "own slots full: the old slots line, not a budget hold" '! started && printf "%s" "$out" | grep -q "^slots: 3/3 busy" && ! printf "%s" "$out" | grep -q "^held:"'
# a bound coordinator: the unscoped list shows only its own Run, so every Run of run-list is read
reset; cfg WF_MACHINE_MAX_WORKERS=6; touch "$T/state/bound"
echo 2 >"$T/state/active"; echo 4 >"$T/state/others"; q "#7 lead" lead 7 -- --agent claude
out=$(NEXT start --ledger "$T/ledger" --run run_x 2>&1)
check "bound scope: falls back to run-list, counts the other Run (2 + 4 holds)" '! started && printf "%s" "$out" | grep -q "^held: machine 6/6" && [ -s "$T/state/runlist_calls" ] && grep -q -- "--run run_y" "$T/state/calls"'
echo 3 >"$T/state/others"
out=$(NEXT start --ledger "$T/ledger" --run run_x 2>&1)
check "bound scope: below the cap starts" 'started'
# paging: the other Run's workers are on page 2
reset; cfg WF_MACHINE_MAX_WORKERS=6; touch "$T/state/paged"
echo 2 >"$T/state/active"; echo 4 >"$T/state/others"; q "#7 lead" lead 7 -- --agent claude
out=$(NEXT start --ledger "$T/ledger" --run run_x 2>&1)
check "paging: follows nextCursor (page 2 holds the other Run's workers)" '! started && printf "%s" "$out" | grep -q "^held: machine 6/6" && grep -q -- "--cursor c2" "$T/state/calls"'
# unreadable listing: a warning, never a hold
reset; cfg WF_MACHINE_MAX_WORKERS=1; touch "$T/state/fail_machine"; echo 2 >"$T/state/active"
q "#7 lead" lead 7 -- --agent claude
out=$(NEXT start --ledger "$T/ledger" --run run_x 2>"$T/err"); rc=$?
check "unreadable machine listing: starts, one warning on stderr" '[ $rc = 0 ] && started && grep -q "^next.sh: budget: machine worker list unreadable" "$T/err"'

# load: 5-minute average against WF_LOAD_MAX (auto = 1.5 x CPUs)
reset; cfg WF_LOAD_MAX=8; echo 9.5 >"$T/state/load5"; q "#7 lead" lead 7 -- --agent claude
out=$(NEXT start --ledger "$T/ledger" --run run_x 2>&1); rc=$?
check "load: 9.5 > 8 holds, queue kept" '[ $rc = 0 ] && ! started && [ -s "$T/ledger/queue" ] && printf "%s" "$out" | grep -q "^held: load 9.5 (5-minute average) > 8"'
echo 7.9 >"$T/state/load5"
out=$(NEXT start --ledger "$T/ledger" --run run_x 2>&1)
check "load: 7.9 <= 8 starts" 'started'
reset; cfg WF_LOAD_MAX=0; echo 99 >"$T/state/load5"; q "#7 lead" lead 7 -- --agent claude
NEXT start --ledger "$T/ledger" --run run_x >/dev/null 2>&1
check "load: WF_LOAD_MAX=0 turns the check off" 'started'
reset; echo 4 >"$T/state/ncpu"; echo 6.5 >"$T/state/load5"; q "#7 lead" lead 7 -- --agent claude
out=$(NEXT start --ledger "$T/ledger" --run run_x 2>&1)
check "load: auto = 1.5 x 4 CPUs = 6, so 6.5 holds" '! started && printf "%s" "$out" | grep -q "^held: load 6.5 .* > 6 "'
echo 5.9 >"$T/state/load5"; NEXT start --ledger "$T/ledger" --run run_x >/dev/null 2>&1
check "load: auto, 5.9 <= 6 starts" 'started'
reset; cfg WF_LOAD_MAX=8; touch "$T/state/uptime_linux"; echo 9.5 >"$T/state/load5"; q "#7 lead" lead 7 -- --agent claude
out=$(NEXT start --ledger "$T/ledger" --run run_x 2>&1)
check "load: reads the Linux uptime format" '! started && printf "%s" "$out" | grep -q "^held: load 9.5"'
reset; cfg WF_LOAD_MAX=8; touch "$T/state/uptime_broken"; q "#7 lead" lead 7 -- --agent claude
out=$(NEXT start --ledger "$T/ledger" --run run_x 2>"$T/err")
check "load: an unreadable uptime warns and does not hold" 'started && grep -q "^next.sh: budget: load unreadable" "$T/err"'
reset; cfg WF_LOAD_MAX=abc; q "#7 lead" lead 7 -- --agent claude
NEXT start --ledger "$T/ledger" --run run_x >/dev/null 2>"$T/err"
check "load: a non-numeric limit warns and does not hold" 'started && grep -q "WF_LOAD_MAX" "$T/err"'
for bad in . 1.5.3 1e3; do
  reset; cfg "WF_LOAD_MAX=$bad"; echo 99 >"$T/state/load5"; q "#7 lead" lead 7 -- --agent claude
  NEXT start --ledger "$T/ledger" --run run_x >/dev/null 2>"$T/err"
  check "load: a malformed limit '$bad' warns and does not hold" 'started && grep -q "WF_LOAD_MAX" "$T/err"'
done
reset; cfg WF_MACHINE_MAX_WORKERS=6; echo 5 >"$T/state/active"
q "#7 lead" lead 7 -- --agent claude
out=$(NEXT start --ledger "$T/ledger" --run run_x --max 9 2>&1)
check "a start of this call: the held line never says none started" '[ "$(grep -c "^orchestration worker-start" "$T/state/calls")" = 0 ] || ! printf "%s" "$out" | grep -q "none started"'
reset; cfg WF_MACHINE_MAX_WORKERS=6; echo 5 >"$T/state/active"
q "#7 lead" lead 7 -- --agent claude; q "#8 lead" lead 8 -- --agent claude
out=$(NEXT start --ledger "$T/ledger" --run run_x --max 9 2>&1)
check "one of two starts: held line without none started" 'printf "%s" "$out" | grep -q "^started: #7 lead" && printf "%s" "$out" | grep -q "^held: machine 6/6 workers.*, 1 queued$"'
mkdir -p "$T/sp ace"; reset; cfg WF_LOAD_MAX=8; echo 9.5 >"$T/state/load5"; q "#7 lead" lead 7 -- --agent claude
out=$(cd "$T" && NEXT start --ledger "sp ace/../ledger" --run run_x 2>&1)
check "the wait command quotes its paths and makes the ledger absolute" 'printf "%s" "$out" | grep -qF "$T/ledger --run run_x"; eval "set -- $(printf "%s" "$out" | tail -1 | sed -n "s/.*run \`\(.*\)\` as a background.*/\1/p")"; [ "$2" = start ] && [ "$5" = --ledger ] && [ "$6" = "$(cd "$T/ledger" && pwd)" ]'
reset; cfg WF_LOAD_MAX=8; echo 9.5 >"$T/state/load5"; q "#7 lead" lead 7 -- --agent claude
echo dispatched >"$T/state/dispatch_status"; : >"$T/state/calls"
out=$(NEXT settle --dispatch ctx_aaa111 --ledger "$T/ledger" --run run_x 2>&1); rc=$?
check "settle: the unsettled proof still wins (exit 2, nothing released)" '[ $rc = 2 ] && ! grep -q "worker-release" "$T/state/calls"'
echo completed >"$T/state/dispatch_status"
out=$(NEXT settle --dispatch ctx_aaa111 --ledger "$T/ledger" --run run_x 2>&1); rc=$?
check "settle under load: released, not started, held line" '[ $rc = 0 ] && grep -q "worker-release" "$T/state/calls" && ! started && printf "%s" "$out" | grep -q "^held: load"'

# what the coordinator is told: a hold with nothing of this Run running gets no wake from Orca, so the end line says how to wait
reset; cfg WF_LOAD_MAX=8; echo 9.5 >"$T/state/load5"; q "#7 lead" lead 7 -- --agent claude
out=$(NEXT start --ledger "$T/ledger" --run run_x 2>&1)
check "hold, no own worker: the end line names --wait and the ledger" 'printf "%s\n" "$out" | tail -1 | grep -q "^next: .*next.sh start --wait .*--ledger"'
echo 1 >"$T/state/active"
out=$(NEXT start --ledger "$T/ledger" --run run_x 2>&1)
check "hold, an own worker running: its report wakes the coordinator, the usual end line" 'printf "%s\n" "$out" | tail -1 | grep -q "^next: end your turn; Orca wakes you"'

# --wait: polls while held and nothing of this Run runs
reset; cfg WF_LOAD_MAX=8; echo 9.5 >"$T/state/load5"; q "#7 lead" lead 7 -- --agent claude
( sleep 1; echo 1.0 >"$T/state/load5.new"; mv "$T/state/load5.new" "$T/state/load5" ) &
out=$(NEXT_POLL=1 NEXT start --ledger "$T/ledger" --run run_x --wait 20 2>&1); rc=$?; wait
check "--wait: starts once the load drops" '[ $rc = 0 ] && started && printf "%s" "$out" | grep -q "^started: #7 lead"'
reset; cfg WF_LOAD_MAX=8; echo 9.5 >"$T/state/load5"; q "#7 lead" lead 7 -- --agent claude
t0=$SECONDS; out=$(NEXT_POLL=1 NEXT start --ledger "$T/ledger" --run run_x --wait 2 2>&1); rc=$?; dt=$((SECONDS - t0))
check "--wait: out of time ends with the held line, exit 0, task queued" '[ $rc = 0 ] && ! started && [ -s "$T/ledger/queue" ] && [ $dt -ge 2 ] && [ $dt -lt 10 ] && printf "%s" "$out" | grep -q "^held: load"'
reset; cfg WF_MACHINE_MAX_WORKERS=6; echo 2 >"$T/state/active"; echo 4 >"$T/state/others"; q "#7 lead" lead 7 -- --agent claude
t0=$SECONDS; out=$(NEXT_POLL=1 NEXT start --ledger "$T/ledger" --run run_x --wait 30 2>&1); dt=$((SECONDS - t0))
check "--wait: does not wait while a worker of this Run runs (its report wakes you)" '[ $dt -lt 5 ] && printf "%s" "$out" | grep -q "^next.sh: --wait does not poll while 2 worker(s)"'
NEXT start --ledger "$T/ledger" --wait abc >/dev/null 2>&1; rc=$?; check "--wait needs whole seconds (64)" '[ $rc = 64 ]'

# #230: heavy non-worker jobs (wf_heavy_jobs) take machine slots; the hook prints one line per job and logs each run to heavy_runs
hook() { cfg 'wf_heavy_jobs() { echo x >>"$STUB_STATE/heavy_runs"; cat "$STUB_STATE/heavy"; }'; }
hruns() { [ -f "$T/state/heavy_runs" ] && wc -l <"$T/state/heavy_runs" | tr -d ' ' || echo 0; }
hreset() { reset; rm -f "$T/state/heavy" "$T/state/heavy_runs"; }
hreset; hook; printf 'build\nsim\n' >"$T/state/heavy"; echo 2 >"$T/state/active"; echo 2 >"$T/state/others"
q "#7 lead" lead 7 -- --agent claude
out=$(NEXT start --ledger "$T/ledger" --run run_x 2>&1); rc=$?
check "heavy: 4 workers + 2 heavy jobs = 6/6 holds and names them" '[ $rc = 0 ] && ! started && printf "%s" "$out" | grep -qF "held: machine 4 workers + 2 heavy jobs (build, sim) = 6/6 over all Runs (WF_MACHINE_MAX_WORKERS)"'
printf 'build\n' >"$T/state/heavy"; : >"$T/state/calls"
out=$(NEXT start --ledger "$T/ledger" --run run_x 2>&1)
check "heavy: 4 workers + 1 heavy job = 5/6 starts" 'started'
hreset; hook; printf '  build  \n\n   \nsim\n' >"$T/state/heavy"; echo 2 >"$T/state/active"; echo 2 >"$T/state/others"
q "#7 lead" lead 7 -- --agent claude
out=$(NEXT start --ledger "$T/ledger" --run run_x 2>&1)
check "heavy: blank lines do not count, names are trimmed" '! started && printf "%s" "$out" | grep -qF "+ 2 heavy jobs (build, sim) = 6/6"'
hreset; hook; printf 'a\nb\nc\nd\ne\n' >"$T/state/heavy"; echo 1 >"$T/state/active"
q "#7 lead" lead 7 -- --agent claude
out=$(NEXT start --ledger "$T/ledger" --run run_x 2>&1)
check "heavy: more than 3 jobs: 3 names and +k" '! started && printf "%s" "$out" | grep -qF "machine 1 workers + 5 heavy jobs (a, b, c, +2) = 6/6"'
hreset; hook; printf 'build\n' >"$T/state/heavy"; echo 1 >"$T/state/active"; echo 4 >"$T/state/others"
q "#7 lead" lead 7 -- --agent claude
out=$(NEXT start --ledger "$T/ledger" --run run_x 2>&1)
check "heavy: one job reads 'heavy job'" 'printf "%s" "$out" | grep -qF "machine 5 workers + 1 heavy job (build) = 6/6"'
hreset; hook; printf 'build\n' >"$T/state/heavy"; echo 1 >"$T/state/active"
q "#7 lead" lead 7 -- --agent claude; q "#8 lead" lead 8 -- --agent claude
NEXT start --ledger "$T/ledger" --run run_x --max 9 >/dev/null 2>&1
check "heavy: the hook runs once per call (two starts)" '[ "$(hruns)" = 1 ] && [ "$(grep -c "^orchestration worker-start" "$T/state/calls")" = 2 ]'
hreset; hook; cfg WF_MACHINE_MAX_WORKERS=0; printf 'a\nb\nc\nd\ne\nf\n' >"$T/state/heavy"; q "#7 lead" lead 7 -- --agent claude
NEXT start --ledger "$T/ledger" --run run_x >/dev/null 2>&1
check "heavy: cap off: the hook is not run, starts" 'started && [ "$(hruns)" = 0 ]'
hreset; hook; printf 'a\nb\nc\nd\ne\nf\n' >"$T/state/heavy"; q "#7 lead" lead 7 -- --agent claude
NEXT start --ledger "$T/ledger" --run run_x --ignore-budget >/dev/null 2>&1
check "heavy: --ignore-budget: the hook is not run, starts" 'started && [ "$(hruns)" = 0 ]'
hreset; hook; touch "$T/state/fail_machine"; printf 'a\nb\nc\nd\ne\nf\n' >"$T/state/heavy"; q "#7 lead" lead 7 -- --agent claude
NEXT start --ledger "$T/ledger" --run run_x >/dev/null 2>&1
check "heavy: unreadable worker list: heavy jobs are not counted alone, the hook is not run" 'started && [ "$(hruns)" = 0 ]'
hreset; cfg 'wf_heavy_jobs() { echo build; echo "hook note" >&2; return 3; }'; echo 5 >"$T/state/active"
q "#7 lead" lead 7 -- --agent claude
NEXT start --ledger "$T/ledger" --run run_x --max 9 >/dev/null 2>"$T/err"; rc=$?
check "heavy: a failing hook warns, counts 0, passes its stderr through" '[ $rc = 0 ] && started && grep -q "^next.sh: budget: wf_heavy_jobs failed (exit 3), heavy jobs not counted" "$T/err" && grep -q "^hook note" "$T/err"'
hreset; cfg 'wf_heavy_jobs() { echo build; sleep 30; }'; echo 5 >"$T/state/active"
q "#7 lead" lead 7 -- --agent claude
t0=$SECONDS; NEXT_HEAVY_SECS=1 NEXT start --ledger "$T/ledger" --run run_x --max 9 >/dev/null 2>"$T/err"; rc=$?; dt=$((SECONDS - t0))
check "heavy: a hung hook is killed after NEXT_HEAVY_SECS, warns, counts 0" '[ $rc = 0 ] && started && [ $dt -lt 25 ] && grep -q "^next.sh: budget: wf_heavy_jobs timed out after 1 s" "$T/err"'
# no timer in the test (#240): the hook sleeps far longer than NEXT_HEAVY_SECS, next.sh waits for the killed hook before it
# returns, so right after it returns the hook's shell is dead and never reached its touch. `sh -c 'echo $PPID'` records the
# hook's own shell (bash 3.2 has no $BASHPID).
hreset; cfg 'wf_heavy_jobs() { sh -c "echo \$PPID" >"$STUB_STATE/hookpid"; sleep 30; touch "$STUB_STATE/survived"; }'; q "#7 lead" lead 7 -- --agent claude
rm -f "$T/state/hookpid" "$T/state/survived"
NEXT_HEAVY_SECS=1 NEXT start --ledger "$T/ledger" --run run_x >/dev/null 2>&1
hp=$(cat "$T/state/hookpid" 2>/dev/null)
check "heavy: a killed hook does not run on" '[ -n "$hp" ] && ! kill -0 "$hp" 2>/dev/null && [ ! -e "$T/state/survived" ]'
hreset; cfg 'wf_heavy_jobs() { echo "$UNSET_VAR_230"; }'; echo 5 >"$T/state/active"
q "#7 lead" lead 7 -- --agent claude
NEXT start --ledger "$T/ledger" --run run_x --max 9 >/dev/null 2>"$T/err"
check "heavy: an unset variable in the hook is no error (blank line, 0 jobs)" 'started && ! grep -q "wf_heavy_jobs" "$T/err"'
hreset; hook; printf 'build\nsim\n' >"$T/state/heavy"; echo 4 >"$T/state/others"; q "#7 lead" lead 7 -- --agent claude
( sleep 1; : >"$T/state/heavy" ) &
out=$(NEXT_POLL=1 NEXT start --ledger "$T/ledger" --run run_x --wait 20 2>&1); rc=$?; wait
check "heavy: --wait reads the hook again and starts once the job ended" '[ $rc = 0 ] && started && [ "$(hruns)" -ge 2 ]'
# next.sh budget: read-only
hreset; hook; printf 'build\nsim\n' >"$T/state/heavy"; echo 2 >"$T/state/active"; echo 2 >"$T/state/others"; cfg WF_LOAD_MAX=8; echo 3.5 >"$T/state/load5"
rm -rf "$T/ledger"; out=$(NEXT budget 2>&1); rc=$?
check "budget: prints workers, heavy, cap, load and the verdict" '[ $rc = 0 ] && [ "$(printf "%s\n" "$out" | grep -c "")" = 5 ] && printf "%s\n" "$out" | grep -qx "workers: 4 (all Runs)" && printf "%s\n" "$out" | grep -qx "heavy: 2 (build, sim)" && printf "%s\n" "$out" | grep -qx "cap: 6/6" && printf "%s\n" "$out" | grep -qx "load: 3.5 / 8" && printf "%s\n" "$out" | grep -qx "budget: held: machine 4 workers + 2 heavy jobs (build, sim) = 6/6 over all Runs (WF_MACHINE_MAX_WORKERS)"' 
check "budget: touches no queue, ledger or Task" '! grep -qE "task-create|worker-start|task-list" "$T/state/calls" && [ ! -e "$T/ledger" ]'
: >"$T/state/heavy"
out=$(NEXT budget 2>&1)
check "budget: free below the cap, 0 heavy jobs" 'printf "%s\n" "$out" | grep -qx "heavy: 0" && printf "%s\n" "$out" | grep -qx "budget: free"'
hreset; echo 1 >"$T/state/active"; cfg WF_MACHINE_MAX_WORKERS=0; cfg WF_LOAD_MAX=0
out=$(NEXT budget 2>&1); rc=$?
check "budget: no hook, cap and load off" '[ $rc = 0 ] && printf "%s\n" "$out" | grep -qx "heavy: none declared" && printf "%s\n" "$out" | grep -qx "cap: off" && printf "%s\n" "$out" | grep -qx "load: off" && printf "%s\n" "$out" | grep -qx "budget: free"'
hreset; cfg 'wf_heavy_jobs() { return 3; }'; touch "$T/state/fail_machine"
out=$(NEXT budget 2>/dev/null)
check "budget: a failing hook and an unreadable list are named" 'printf "%s\n" "$out" | grep -qx "heavy: unreadable (exit 3)" && printf "%s\n" "$out" | grep -qx "workers: unreadable" && printf "%s\n" "$out" | grep -qx "cap: not applied (worker list unreadable)"'

# empty queue
reset
out=$(NEXT start --ledger "$T/ledger" 2>&1); rc=$?
check "empty queue: exit 0 with end-turn line" '[ $rc = 0 ] && printf "%s" "$out" | grep -q "queue: empty" && printf "%s" "$out" | grep -q "^next: end your turn"'

# the skill dir itself at a path with a space (worker worktrees can live under such paths): re-run this suite from a copy
if [ -z "${WF_TEST_SPACED:-}" ]; then
  mkdir -p "$T/a b/skills/skill" "$T/a b/bin"; cp "$DIR"/*.sh "$DIR/task-template.md" "$T/a b/skills/skill/"; cp "$DIR"/../../bin/*.sh "$T/a b/bin/"
  sout=$(cd "$T" && WF_TEST_SPACED=1 PATH="$T/bin:$PATH" bash "$T/a b/skills/skill/test-next.sh" 2>&1); rc=$?
  check "suite passes from a skill dir with a space" '[ $rc = 0 ]'
  [ $rc = 0 ] || printf "%s\n" "$sout" | sed "s/^/  spaced: /"
fi

# usage
NEXT settle --ledger "$T/ledger" >/dev/null 2>&1; rc=$?; check "settle without --dispatch exits 64" '[ $rc = 64 ]'
NEXT bogus >/dev/null 2>&1; rc=$?; check "unknown command exits 64" '[ $rc = 64 ]'

echo "next: $((n - fail))/$n passed"
[ $fail = 0 ]
