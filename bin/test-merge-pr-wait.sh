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
    if [ "$*" = "pr checks 7 --json name,workflow" ]; then jq -c '[.[] | {name, workflow: "t"}]' <<<"$l"; else printf '%s\n' "$l"; fi ;;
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
reads() { echo $(($(grep -c 'pr checks 7 --json name,bucket' "$T/gh.log") - 1)); }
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

fx_done merge-pr-wait
