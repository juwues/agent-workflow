#!/usr/bin/env bash
# Integration tests for merge-pr.sh prep's bounded CI wait (#199): one prep call polls the gate of the head it leaves
# until it passes (ready), a check fails (NOT READY) or the budget ends (WAIT); a head that moves is never read as its own.
# Local bare origin, gh stubbed with answers that change per call.
# Run: bash bin/test-merge-pr-wait.sh
set -u
DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=testkit.sh
. "$DIR/testkit.sh" # $T, isolation, pinned git (main, no background gc), gh/ssh stubs, eq
unset WF_NO_WAIT_CI WF_REQUIRED_CHECKS MERGE_PR_CI_WAIT MERGE_PR_CI_POLL_SECS
q() { git -c user.email=t@t -c user.name=t "$@"; }

# Repo: bare origin, main checkout $R/main, PR worktree $R/wt on feat/7-x (PR 7 closes #70), main ahead of the branch;
# a workflow runs on pull_request (arms the no-check WAIT on a fresh head)
R="$T/r"; mkdir -p "$R"; git init -q --bare "$R/origin.git"; git clone -q "$R/origin.git" "$R/main" 2>/dev/null
cd "$R/main" || exit 1
q checkout -q -b main; mkdir -p .claude .github/workflows
cat >.claude/issue-workflow.sh <<'EOF'
wf_verify() { echo verify-ok; }
WF_PREP_SKIP_DISJOINT=0
EOF
printf 'on: pull_request\njobs:\n  test:\n' >.github/workflows/t.yml
echo a >a; q add -A; q commit -qm init; q push -q origin main 2>/dev/null
q worktree add -q -b feat/7-x "$R/wt" 2>/dev/null
(cd "$R/wt" && echo b >b && q add b && q commit -qm b && q push -q -u origin feat/7-x 2>/dev/null)
echo c >c; q add c; q commit -qm c; q push -q origin main 2>/dev/null

# $T/ckseq: one answer per line for the checks (a JSON array of {name,bucket}, NONE = no checks reported, BAD = unreadable);
# the bucket read takes the first line off (the check-name read too when it stops the gate there: NONE, BAD), the last one
# stays. $T/headseq: the PR head per read the same way (ORIGIN =
# the branch on origin); no file: origin's head.
fx_gh_stub <<'EOF'
  "pr view 7 --json state,headRefName,baseRefName,labels,body")
    jq -nc '{state: "OPEN", headRefName: "feat/7-x", baseRefName: "main", labels: [], body: "Closes #70\n## Review\nroute: lead · by: opus\nlows: 0\n"}' ;;
  "pr checks 7 --json name,workflow"|"pr checks 7 --json name,bucket")
    l='[]'; [ ! -f "$T/ckseq" ] || l=$(head -1 "$T/ckseq")
    if { [ "$*" = "pr checks 7 --json name,bucket" ] || [ "$l" = NONE ] || [ "$l" = BAD ]; } && [ -f "$T/ckseq" ] && [ "$(wc -l <"$T/ckseq")" -gt 1 ]; then
      tail -n +2 "$T/ckseq" >"$T/ckseq.t"; mv "$T/ckseq.t" "$T/ckseq"
    fi
    case "$l" in
      NONE) echo "no checks reported on the 'feat/7-x' branch" >&2; exit 1 ;;
      BAD) echo "HTTP 502" >&2; exit 1 ;;
    esac
    if [ "$*" = "pr checks 7 --json name,workflow" ]; then jq -c '[.[] | {name, workflow: "t"}]' <<<"$l"; else printf '%s\n' "$l" | tee "$T/ck-last"; fi ;;
  "pr checks 7 --json name,bucket,link") cat "$T/ck-last" ;; # the answer the bucket read just gave (#207: it carries the links)
  "api repos/acme/widgets/actions/jobs/"*) f=$T/job-${2##*/}; [ -f "$f" ] || { echo "HTTP 404" >&2; exit 1; }; cat "$f" ;;
  "api repos/acme/widgets/actions/runs/"*) # $T/runq-<id>: one run JSON per line per call, the last one stays
    q=$T/runq-${2##*/}; [ -f "$q" ] || { echo "HTTP 404" >&2; exit 1; }
    head -1 "$q"; [ "$(wc -l <"$q")" -le 1 ] || { tail -n +2 "$q" >"$q.t"; mv "$q.t" "$q"; } ;;
  "run rerun "*) [ ! -f "$T/rerunfail" ] || { echo "HTTP 403: This workflow is already running" >&2; exit 1; }; echo "$*" >>"$T/reruns" ;;
  "pr view 7 --json files"*) printf 'b\t1\t0\n' ;;
  "pr diff 7 --name-only") echo b ;;
  "pr view 7 --json headRefOid"*)
    h=ORIGIN; if [ -f "$T/headseq" ]; then h=$(head -1 "$T/headseq")
      [ "$(wc -l <"$T/headseq")" -le 1 ] || { tail -n +2 "$T/headseq" >"$T/headseq.t"; mv "$T/headseq.t" "$T/headseq"; }; fi
    [ "$h" = ORIGIN ] && git -C "$R/origin.git" rev-parse refs/heads/feat/7-x || echo "$h" ;;
  "issue view 70 --json labels"*) : ;;
EOF
export R MERGE_PR_HEAD_POLLS=2 MERGE_PR_POLL_SECS=0
prep() { : >"$T/gh.log"; out=$(cd "$R/main" && env "$@" bash "$DIR/merge-pr.sh" prep 7 2>&1); rc=$?; [ -z "${DBG:-}" ] || printf '%s\n--\n' "$out" >&2; }
has() { printf '%s\n' "$out" | grep -cE -- "$1"; }
# how often the gate read the checks (prep's fail-closed read before the merge not counted)
reads() { echo $(($(grep -c 'pr checks 7 --json name,bucket$' "$T/gh.log") - 1)); }
seq_() { printf '%s\n' '[]' "$@" >"$T/ckseq"; } # the first answer is for that read before the merge
P='[{"name":"test","bucket":"pending"}]'; P2='[{"name":"test","bucket":"pending"},{"name":"lint","bucket":"pending"}]'
OK='[{"name":"test","bucket":"pass"}]'; KO='[{"name":"test","bucket":"fail"}]'
W="MERGE_PR_CI_WAIT=60 MERGE_PR_CI_POLL_SECS=0"

# 1. behind: merges, pushes, then waits in the same call until the pushed head's CI passes
seq_ "$P" "$P" "$OK"; prep $W
eq "push, then pending twice, then pass: one call ends ready" "$rc:$(has '^ready: gh pr merge 7 --merge$'):$(has '^WAIT'):$(reads)" "0:1:0:3"
eq "... it pushed the merged head first" "$(has 'behind origin/main: merging'):$(git -C "$R/origin.git" rev-parse refs/heads/feat/7-x)" "1:$(git -C "$R/wt" rev-parse HEAD)"
eq "... one progress line for one reason, not one per poll" "$(has '^waiting up to 1 min for CI on [0-9a-f]{7}: CI pending: test \(rerun prep when it is done\)$')" 1
mine=$(git -C "$R/wt" rev-parse HEAD)

# 2. a failing check during the wait: NOT READY at that poll, not at the end of the budget
seq_ "$P" "$KO"; prep $W
eq "pending, then fail: NOT READY at once" "$rc:$(has '^CI: failed check\(s\): test'):$(has '^ready:'):$(reads)" "1:1:0:2"
seq_ "$P" "$P" '[{"name":"test","bucket":"cancel"}]'; prep $W
eq "cancelled during the wait: NOT READY" "$rc:$(has '^NOT READY #7')" "1:1"

# 3. the reason changes: one line per reason
seq_ "$P2" "$P2" "$P" "$OK"; prep $W
eq "two reasons: two progress lines, then ready" "$rc:$(has '^waiting up to'):$(has 'CI pending: test lint'):$(has '^ready:')" "0:2:1:1"

# 4. the budget ends: WAIT with today's reason and the time waited
seq_ "$P"; prep MERGE_PR_CI_WAIT=2 MERGE_PR_CI_POLL_SECS=1
eq "pending past the budget: WAIT with the waited time" "$rc:$(has '^WAIT #7: CI pending: test \(rerun prep when it is done\) \(prep waited 0 min [0-9] s\)$'):$(has '^ready:')" "2:1:0"
eq "... it polled more than once" "$([ "$(reads)" -ge 2 ] && echo yes)" yes
eq "... and verified nothing again (same head)" "$(has '^verify-ok'):$(has 'verified before by prep')" "0:1"

# 5. MERGE_PR_CI_WAIT=0 is today's prep: the first WAIT exits, no progress line, no waited time
seq_ "$P" "$OK"; prep MERGE_PR_CI_WAIT=0
eq "budget 0: WAIT at once as before" "$rc:$(has '^WAIT #7: CI pending: test \(rerun prep when it is done\)$'):$(has '^waiting'):$(reads)" "2:1:0:1"

# 6. the PR head moves during the wait (a push by someone else): stop at once, never read its checks as this head's
printf 'ORIGIN\n%s\n' 1234567890abcdef >"$T/headseq"; seq_ "$P" "$OK"; prep $W
eq "head moved during the wait: WAIT naming it, at once, no ready" "$rc:$(has '^WAIT #7: the PR head moved to 1234567 during the wait \(rerun prep\) \(prep waited 0 min [0-9] s\)$'):$(has '^ready:'):$(has 'prep waited 0 min')" "2:1:0:1"
eq "... the moved head's checks were not read" "$(reads)" 1
# moved between the head read and the check read: the read after the checks catches it
printf 'ORIGIN\n%s\n' 1234567890abcdef >"$T/headseq"; seq_ "$OK"; prep $W
eq "head moved while its checks were read: WAIT, no ready" "$rc:$(has 'the PR head moved to 1234567'):$(has '^ready:')" "2:1:0"
rm -f "$T/headseq"
# GitHub reports the pushed head late (never seen before): no move, waited for, then ready
printf 'old0\nold0\nORIGIN\n' >"$T/headseq"; seq_ "$OK"; prep $W
eq "head reported late: waits, then ready" "$rc:$(has 'GitHub has not reported the pushed head yet'):$(has '^ready:')" "0:1:1"
eq "... budget 0: today's WAIT" "$(printf 'old0\nold0\nORIGIN\n' >"$T/headseq"; prep MERGE_PR_CI_WAIT=0; echo "$rc:$(has '^WAIT #7: GitHub has not reported the pushed head yet \(rerun prep\)$')")" "2:1"
rm -f "$T/headseq"

# 7. unreadable checks inside the budget are polled again; at the end (budget 0) they stay a hard stop. The registration
# window is over (prep-seen an hour old), so the bucket read is the first check read.
gd=$(git -C "$R/wt" rev-parse --absolute-git-dir); echo "$mine $(($(date +%s) - 3600))" >"$gd/prep-seen"
seq_ BAD "$OK"; prep $W
eq "checks unreadable once, then pass: ready" "$rc:$(has '^ready:')" "0:1"
echo "$mine $(($(date +%s) - 3600))" >"$gd/prep-seen"; seq_ BAD; prep MERGE_PR_CI_WAIT=0
eq "... unreadable with no budget left: die as before" "$rc:$(has 'cannot read CI checks of PR #7 after the push')" "64:1"

# 8. no check registered yet on the fresh head although a workflow runs on pull_request: waited for, then ready
echo "$mine $(date +%s)" >"$gd/prep-seen"
seq_ NONE NONE "$OK"; prep $W
eq "no check registered, then registered: ready" "$rc:$(has 'no check registered on head'):$(has '^ready:')" "0:1:1"

# 9. bad values fall back to the defaults with a note (never a loop without an end, never a crash)
seq_ "$OK"; prep MERGE_PR_CI_WAIT=abc MERGE_PR_CI_POLL_SECS=-1
eq "non-numeric budget and poll: notes, defaults, ready" "$rc:$(has "^note: MERGE_PR_CI_WAIT='abc' is no number of seconds: 1200$"):$(has "^note: MERGE_PR_CI_POLL_SECS='-1' is no number of seconds: 30$"):$(has '^ready:')" "0:1:1:1"

# 10. WF_NO_WAIT_CI=1 waits for nothing
echo 'WF_NO_WAIT_CI=1' >>"$R/main/.claude/issue-workflow.sh"
seq_ "$P"; prep $W
sed -i.bak '$d' "$R/main/.claude/issue-workflow.sh"; rm -f "$R/main/.claude/issue-workflow.sh.bak"
eq "WF_NO_WAIT_CI=1: no wait, pending noted, ready" "$rc:$(has '^waiting'):$(has 'not waited for \(WF_NO_WAIT_CI=1\)'):$(has '^ready:'):$(reads)" "0:0:1:1:1"

# 11. an invalid WF_REQUIRED_CHECKS list stays NOT READY at once
echo 'WF_REQUIRED_CHECKS="lint test"' >>"$R/main/.claude/issue-workflow.sh"
seq_ '[{"name":"lint","bucket":"pass"},{"name":"test","bucket":"pending"}]'; prep $W
eq "space-separated required list: NOT READY at once" "$rc:$(has '^NOT READY #7'):$(reads)" "1:1:1"
sed -i.bak '$d' "$R/main/.claude/issue-workflow.sh"; rm -f "$R/main/.claude/issue-workflow.sh.bak"

# 12. a runner-less cancel (#207): GitHub dropped the job from the queue without a runner; proven by the jobs API only.
# Inside the wait prep reruns its run once (attempt 1) and waits for the rerun; anything unproven stays NOT READY.
L='https://github.com/acme/widgets/actions/runs/11/job/21'
C='[{"name":"test","bucket":"cancel","link":"'$L'"}]'
job() { printf '{"id":%s,"run_attempt":%s,"conclusion":"cancelled","runner_name":"","runner_id":0,"steps":[],"created_at":"2026-01-01T10:00:00Z","completed_at":"2026-01-01T10:15:00Z"}' "$1" "$2"; }
run() { # run <attempt> <status> [conclusion]: a completed run concludes failure (GitHub's drop) unless given
  local c=${3:-}; [ -n "$c" ] || { [ "$2" = completed ] && c=failure || c=null; }; [ "$c" = null ] || c="\"$c\""
  printf '{"id":11,"run_attempt":%s,"status":"%s","conclusion":%s}\n' "$1" "$2" "$c"; }
rl() { job 21 1 >"$T/job-21"; run 1 completed >"$T/runq-11"; rm -f "$T/reruns" "$T/rerunfail"; } # the default: attempt 1, runner-less
reruns() { [ -f "$T/reruns" ] && wc -l <"$T/reruns" | tr -d ' ' || echo 0; }
old="CI: failed check(s): test"
rl; seq_ "$C" "$P" "$OK"; prep $W
eq "runner-less cancel: rerun once, wait, ready" "$rc:$(reruns):$(cat "$T/reruns"):$(has '^ready:')" "0:1:run rerun 11 --failed -R acme/widgets:1"
eq "... the rerun line" "$(has '^test got no runner \(runner-less cancel, run 11\): rerun started$')" 1
eq "... the wait names the rerun" "$(has '^waiting up to 1 min for CI on [0-9a-f]{7}: CI pending: rerun of test \(run 11\) after a runner-less cancel')" 1
rl; seq_ "$C" "$KO"; prep $W
eq "the rerun fails for real: NOT READY" "$rc:$(reruns):$(has "^$(printf '%s' "$old" | sed 's/[()]/\\&/g')\$")" "1:1:1"
rl; printf '%s\n%s\n' "$(run 1 completed)" "$(run 2 queued)" >"$T/runq-11"; seq_ "$C" "$C" "$OK"; prep $W
eq "the check list lags, the run shows attempt 2 queued: wait, no second rerun" "$rc:$(reruns):$(has '^ready:')" "0:1:1"
rl; seq_ "$C" "$C" "$OK"; prep $W
eq "the check list and the run lag (attempt 1 still): no second rerun in the same call" "$rc:$(reruns):$(has '^ready:')" "0:1:1"
rl; job 23 2 >"$T/job-23"; run 2 completed >"$T/runq-11"
seq_ '[{"name":"test","bucket":"cancel","link":"https://github.com/acme/widgets/actions/runs/11/job/23"}]'; prep $W
eq "attempt 2 (dropped again, or rerun by hand): NOT READY with the command, no rerun" "$rc:$(reruns):$(has '^CI: test cancelled without a runner \(runner-less cancel, not a test failure; run 11, attempt 2\): gh run rerun 11 --failed -R acme/widgets, then prep again$')" "1:0:1"
rl; printf '%s\n%s\n' "$(run 1 completed)" "$(run 2 completed)" >"$T/runq-11"
seq_ "$C" "$P" '[{"name":"test","bucket":"cancel","link":"https://github.com/acme/widgets/actions/runs/11/job/23"}]'; prep $W
eq "rerun, then dropped again: one rerun, then NOT READY" "$rc:$(reruns):$(has 'attempt 2\): gh run rerun 11')" "1:1:1"
rl; touch "$T/rerunfail"; seq_ "$C"; prep $W
eq "a refused rerun: NOT READY naming gh's error and the command" "$rc:$(has '^CI: test cancelled without a runner \(runner-less cancel, not a test failure; run 11\): its rerun was refused \(HTTP 403: This workflow is already running\): gh run rerun 11 --failed -R acme/widgets, then prep again$')" "1:1"
rl; seq_ "$C" "$OK"; prep MERGE_PR_CI_WAIT=0
eq "budget 0: rerun, then WAIT at once" "$rc:$(reruns):$(has '^WAIT #7: CI pending: rerun of test \(run 11\) after a runner-less cancel \(rerun prep when it is done\)$')" "2:1:1"
# not proven: NOT READY exactly as before, nothing rerun
notproven() { rl; "$@"; seq_ "$C" "$OK"; prep $W; echo "$rc:$(reruns):$(has '^CI: failed check\(s\): test$'):$(has 'runner-less')"; }
eq "a cancel with steps (a timeout, a cancel mid-run)" "$(notproven eval 'job 21 1 | jq -c ".steps = [{}]" >"$T/job-21"')" "1:0:1:0"
eq "a cancel with a runner" "$(notproven eval 'job 21 1 | jq -c ".runner_name = \"GitHub Actions 3\"" >"$T/job-21"')" "1:0:1:0"
eq "cancelled after 5 min in the queue (concurrency, by hand)" "$(notproven eval 'job 21 1 | jq -c ".completed_at = \"2026-01-01T10:05:00Z\"" >"$T/job-21"')" "1:0:1:0"
eq "no runner_name field" "$(notproven eval 'job 21 1 | jq -c "del(.runner_name)" >"$T/job-21"')" "1:0:1:0"
eq "the job unreadable" "$(notproven rm -f "$T/job-21")" "1:0:1:0"
eq "the run unreadable" "$(notproven rm -f "$T/runq-11")" "1:0:1:0"
eq "the run itself cancelled (a newer push's concurrency group, by hand): no rerun" "$(notproven eval 'run 1 completed cancelled >"$T/runq-11"')" "1:0:1:0"
rl; seq_ '[{"name":"test","bucket":"cancel","link":"https://ci.example.com/build/5"}]'; prep $W
eq "a cancel of another app (no Actions job link)" "$rc:$(reruns):$(has '^CI: failed check\(s\): test$')" "1:0:1"
rl; seq_ '[{"name":"test","bucket":"fail","link":"'$L'"}]'; prep $W
eq "a real failure with an Actions link: no job read, no rerun" "$rc:$(reruns):$(grep -c 'actions/jobs' "$T/gh.log")" "1:0:0"
rl; seq_ '[{"name":"test","bucket":"cancel","link":"'$L'"},{"name":"lint","bucket":"fail","link":"https://github.com/acme/widgets/actions/runs/12/job/22"}]'; prep $W
eq "a runner-less cancel next to a real failure: NOT READY as before, no rerun" "$rc:$(reruns):$(has '^CI: failed check\(s\): test lint$')" "1:0:1"
echo 'WF_NO_WAIT_CI=1' >>"$R/main/.claude/issue-workflow.sh"
rl; seq_ "$C" "$OK"; prep $W
eq "WF_NO_WAIT_CI=1: no rerun (pending would pass), NOT READY with the command" "$rc:$(reruns):$(has '^CI: test cancelled without a runner \(runner-less cancel, not a test failure; run 11, attempt 1\): gh run rerun 11 --failed -R acme/widgets, then prep again$'):$(has '^ready:')" "1:0:1:0"
rl; run 2 queued >"$T/runq-11"; seq_ "$C" "$OK"; prep $W
eq "WF_NO_WAIT_CI=1, a rerun in progress behind a lagging list: NOT READY, never a pass" "$rc:$(reruns):$(has 'its rerun not done'):$(has '^ready:')" "1:0:1:0"
sed -i.bak '$d' "$R/main/.claude/issue-workflow.sh"; rm -f "$R/main/.claude/issue-workflow.sh.bak"
echo 'WF_REQUIRED_CHECKS="test"' >>"$R/main/.claude/issue-workflow.sh"
rl; seq_ '[{"name":"test","bucket":"cancel","link":"'$L'"},{"name":"lint","bucket":"fail","link":"https://github.com/acme/widgets/actions/runs/12/job/22"}]' "$OK"; prep $W
eq "WF_REQUIRED_CHECKS: the required check's runner-less cancel is rerun, an optional failure ignored" "$rc:$(reruns):$(has '^ready:')" "0:1:1"
echo 'WF_REQUIRED_CHECKS="lint"' >>"$R/main/.claude/issue-workflow.sh"
rl; seq_ '[{"name":"test","bucket":"pass"},{"name":"lint","bucket":"cancel","link":"https://github.com/acme/widgets/actions/runs/12/job/22"}]'; prep $W
eq "WF_REQUIRED_CHECKS: an unproven required cancel stays NOT READY" "$rc:$(reruns):$(has '^CI: failed check\(s\): lint$')" "1:0:1"
sed -i.bak '$d' "$R/main/.claude/issue-workflow.sh"; sed -i.bak '$d' "$R/main/.claude/issue-workflow.sh"; rm -f "$R/main/.claude/issue-workflow.sh.bak"

fx_done merge-pr-wait
