#!/usr/bin/env bash
# Integration tests for merge-pr.sh prep/after and config loading, against a local bare origin (gh stubbed).
# Run: bash bin/test-merge-pr-git.sh
set -u
DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=testkit.sh
. "$DIR/testkit.sh" # $T, isolation, pinned git (main, no background gc), gh/ssh stubs, eq
first() { awk '{print $1; exit}'; }
q() { git -c user.email=t@t -c user.name=t "$@"; }

# C1: unquoted ** globs in the config must stay patterns, even where matching files exist.
mkdir -p "$T/g/.claude" "$T/g/store" "$T/g/server/api"; git -C "$T/g" init -q
touch "$T/g/store/tasks.ts" "$T/g/server/api/a.ts"
echo 'WF_RISK_GLOBS=(store/** server/**)' >"$T/g/.claude/issue-workflow.sh"
eq "unquoted glob, new file" "$(cd "$T/g" && printf 'store/new.ts\n' >f && bash "$DIR/merge-pr.sh" route --files f | first)" "reviewer:"
eq "unquoted glob, nested path" "$(cd "$T/g" && printf 'server/api/x/y.ts\n' >f && bash "$DIR/merge-pr.sh" route --files f | first)" "reviewer:"

# I5/M3: every closing reference, line-anchored.
# #145: `owner/repo#n` only when owner/repo is the PR's repo (WF_REPO here; any case)
printf 'This fixes #488 regression.\nCloses #10\nCloses #11\nFixes acme/widgets#12\nFixes other/lib#13\n- resolves Acme/Widgets#14\n' >"$T/bi"
eq "issues-of all closing refs of this repo" "$(WF_REPO=acme/widgets bash "$DIR/merge-pr.sh" issues-of "$T/bi" | tr '\n' ' ')" "10 11 12 14 "
printf 'Fixes other/lib#13\n' >"$T/bi"
eq "issues-of: only another repo's issue: none, exit 1" "$(WF_REPO=acme/widgets bash "$DIR/merge-pr.sh" issues-of "$T/bi"; echo "rc=$?")" "rc=1"

# Repo: bare origin, main checkout, PR worktree feat/7-x; main moves on after the branch.
R="$T/int"; mkdir -p "$R"; git init -q --bare "$R/origin.git"
git clone -q "$R/origin.git" "$R/main" 2>/dev/null
cd "$R/main" || exit 1
q checkout -q -b main
mkdir .claude
cat >.claude/issue-workflow.sh <<'EOF'
wf_verify() { [ ! -f "$T/mktsfail" ] || { echo "$RANDOM $RANDOM fail" >ts.out; return 1; }; [ ! -f "$T/FAILVERIFY" ] || { echo verify-failed; return 1; }; [ ! -f "$T/mkcov" ] || : >cov.out; [ ! -f "$T/mkuml" ] || echo u >"ü.out"; [ ! -f "$T/mkts" ] || echo "$RANDOM $RANDOM $(date +%s)" >ts.out; [ ! -f "$T/rewrite" ] || echo x >>a
  if [ -f "$T/restore" ]; then c=$(cat a); echo x >>a; git status -s >/dev/null; printf '%s\n' "$c" >a; git status -s >/dev/null; fi; echo verify-ok; }
wf_after_merge() { echo "after-merge in $(basename "$PWD") on $(git branch --show-current) keep=$WF_KEEP_CWD"; [ -z "${WF_TEST_RM:-}" ] || rm -rf "$WF_TEST_RM"; }
WF_PREP_SKIP_DISJOINT=0 # these cases expect the push path; the CI skip (#94) has its own suite, test-merge-pr-skip.sh
EOF
echo a >a; q add -A; q commit -qm init; q push -q origin main 2>/dev/null
q worktree add -q -b feat/7-x "$R/wt" 2>/dev/null
(cd "$R/wt" && echo b >b && q add b && q commit -qm b && q push -q -u origin feat/7-x 2>/dev/null)
echo c >c; q add c; q commit -qm c; q push -q origin main 2>/dev/null

fx_gh_stub <<'EOF' # PR-specific arms; repo view, actions/runs and the unhandled-call failure are testkit's
  "pr view 7 --json state,headRefName,baseRefName,labels,body")
    # $T/prlabels (a JSON array of {name}) and $T/prbody (the text above `## Review`) override the defaults
    jq -nc --argjson l "$(cat "$T/prlabels" 2>/dev/null || echo '[]')" --arg b "$(cat "$T/prbody" 2>/dev/null || echo 'Closes #70')" \
      '{state: "OPEN", headRefName: "feat/7-x", baseRefName: "main", labels: $l, body: ($b + "\n## Review\nroute: lead · effort: low · by: sonnet\nlows: 0\n")}' ;;
  "api repos/{owner}/{repo}/actions/runs?head_sha="*) # $T/runs/<sha> or $T/runs/any (JSON {workflow_runs}); $T/runsfail: unreadable
    sha=${2#*head_sha=}; sha=${sha%%&*}
    if [ -f "$T/runsfail" ]; then echo "HTTP 502" >&2; exit 1
    elif [ -f "$T/runs/$sha" ]; then cat "$T/runs/$sha"; elif [ -f "$T/runs/any" ]; then cat "$T/runs/any"
    else echo '{"workflow_runs":[]}'; fi ;;
  "pr checks 7 --json name,workflow") # $T/ckwf: the workflow every name belongs to (empty: other apps' checks)
    if [ -f "$T/namesfail" ]; then rm -f "$T/namesfail"; echo "HTTP 502" >&2; exit 1; fi # unreadable once
    if [ -f "$T/lenseq" ]; then l=$(head -1 "$T/lenseq"); tail -n +2 "$T/lenseq" >"$T/lenseq.t"; mv "$T/lenseq.t" "$T/lenseq"
    elif [ -f "$T/checks" ]; then l=$(jq length "$T/checks"); else echo "no checks reported on the 'x' branch" >&2; exit 1; fi
    jq -nc --argjson n "$l" --arg w "$(cat "$T/ckwf" 2>/dev/null)" '[range($n) | {name: "c\(.)", workflow: $w}]'; exit 8 ;; # gh exits non-zero on pending/failed checks, JSON stays valid
  "pr checks 7 --json name,bucket") [ -f "$T/checks" ] || { echo "no checks reported on the 'x' branch" >&2; exit 1; }; cat "$T/checks" ;;
  "pr view 7 --json files"*) printf 'b\t1\t0\n' ;;
  "pr view 7 --json headRefOid"*) if [ -f "$T/stalehead" ]; then echo 0000stale; else git -C "$R/origin.git" rev-parse refs/heads/feat/7-x; fi ;;
  "pr view 7 --json state,headRefOid,baseRefName") printf '{"state":"MERGED","headRefOid":"abc","baseRefName":"main"}' ;;
  "pr view 7 --json state,headRefName,headRefOid,isCrossRepository") printf '{"state":"MERGED","headRefName":"feat/7-x","headRefOid":"%s"}' "$(cat "$OIDFILE")" ;;
  "pr list --state all --head feat/7-x"*) [ ! -f "$T/ghfail" ] || exit 1; printf '[{"number":7,"state":"MERGED","headRefOid":"%s"}]' "$(cat "$OIDFILE")" ;;
  "pr list --state open --base"*) : ;;
  "pr view 7 --json body"*) printf 'Closes #70\n' ;;
  "issue view 70 --json labels"*) cat "$T/ilabels" 2>/dev/null || : ;;
  "issue view 71 --json labels"*) : ;;
  "issue list --label sprint --state open --json number,body --limit 100") [ ! -f "$T/sprintfail" ] || exit 1; cat "$T/sprintlist" 2>/dev/null || echo '[]' ;;
EOF
export OIDFILE="$T/oid" R MERGE_PR_HEAD_POLLS=2 MERGE_PR_POLL_SECS=0 MERGE_PR_CI_WAIT=0
git -C "$R/wt" rev-parse HEAD >"$OIDFILE"

# I3: verify fails after the local merge; a rerun must still verify and push.
touch "$T/FAILVERIFY"
bash "$DIR/merge-pr.sh" prep 7 >/dev/null 2>&1; eq "prep stops on failed verify" "$?" 64
rm "$T/FAILVERIFY"
out=$(bash "$DIR/merge-pr.sh" prep 7 2>&1); rc=$?
eq "rerun verifies and pushes" "$rc:$(printf '%s' "$out" | grep -c verify-ok)" "0:1"
git -C "$R/main" fetch -q origin
eq "remote head contains main" "$(git -C "$R/main" merge-base --is-ancestor origin/main origin/feat/7-x && echo yes)" "yes"

# CI checks: prep refuses on failed, waits on pending, honours WF_REQUIRED_CHECKS.
ck() { printf '%s' "$1" >"$T/checks"; out=$(bash "$DIR/merge-pr.sh" prep 7 2>&1); rc=$?; }
ck '[{"name":"CI / quality","bucket":"fail"},{"name":"lint","bucket":"pass"}]'
eq "ci failed refuses" "$rc:$(printf '%s' "$out" | grep -c 'CI: failed check(s): CI / quality')" "1:1"
eq "ci failed: no ready line" "$(printf '%s' "$out" | grep -c '^ready:')" 0
ck '[{"name":"CI / quality","bucket":"cancel"}]'
eq "ci cancelled refuses" "$rc" 1
rm "$T/checks"
echo 'WF_REQUIRED_CHECKS="CI / quality"' >>"$R/main/.claude/issue-workflow.sh"
ck '[{"name":"other","bucket":"pass"}]'
eq "required check not reported waits" "$rc:$(printf '%s' "$out" | grep -c 'WAIT #7: CI pending: CI / quality(not reported)')" "2:1"
ck '[{"name":"CI / quality","bucket":"pending"}]'
eq "pending waits, no ready line" "$rc:$(printf '%s' "$out" | grep -c '^ready:')" "2:0"
ck '[{"name":"CI / quality","bucket":"pass"},{"name":"flaky","bucket":"fail"}]'
eq "required subset ignores other failure" "$rc:$(printf '%s' "$out" | grep -c '^ready:')" "0:1"
echo 'WF_REQUIRED_CHECKS="CI / quality, build [linux],"' >>"$R/main/.claude/issue-workflow.sh"
mkdir -p "$R/main/b"; : >"$R/main/build l"
ck '[{"name":"CI / quality","bucket":"pass"},{"name":"build [linux]","bucket":"pass"}]'
eq "several names, trimmed, glob chars literal, trailing comma" "$rc:$(printf '%s' "$out" | grep -c '^ready:')" "0:1"
ck '[{"name":"CI / quality","bucket":"pass"}]'
eq "second required name missing waits" "$rc:$(printf '%s' "$out" | grep -c 'build \[linux\](not reported)')" "2:1"
sed -i.bak '$d' "$R/main/.claude/issue-workflow.sh"; rm -f "$R/main/.claude/issue-workflow.sh.bak" "$R/main/build l"; rmdir "$R/main/b"
# #137: a space-separated list is one name no check reports, but its parts are reported names: refused, not waited on
echo 'WF_REQUIRED_CHECKS="lint e2e"' >>"$R/main/.claude/issue-workflow.sh"
ck '[{"name":"lint","bucket":"pass"},{"name":"e2e","bucket":"pending"}]'
eq "space-separated list: NOT READY naming the comma form, no WAIT" "$rc:$(printf '%s' "$out" | grep -c 'NOT READY #7'):$(printf '%s' "$out" | grep -c 'names `lint e2e`.*comma-separated (e.g. `lint,e2e`)'):$(printf '%s' "$out" | grep -c WAIT)" "1:1:1:0"
ck '[{"name":"lint","bucket":"pass"}]'
eq "space-separated list, one part unreported: still waits (names appear with the checks)" "$rc:$(printf '%s' "$out" | grep -c 'WAIT #7')" "2:1"
sed -i.bak '$d' "$R/main/.claude/issue-workflow.sh"; rm -f "$R/main/.claude/issue-workflow.sh.bak"
echo 'WF_REQUIRED_CHECKS="CI / quality"' >>"$R/main/.claude/issue-workflow.sh"
ck '[{"name":"CI","bucket":"pass"},{"name":"/","bucket":"pass"},{"name":"quality","bucket":"pass"}]'
eq "a name with spaces whose parts are reported checks but that is not itself reported: refused" "$rc" 1
ck '[{"name":"CI / quality","bucket":"pass"},{"name":"CI","bucket":"pass"},{"name":"quality","bucket":"pass"}]'
eq "a name with spaces that is reported: fine" "$rc:$(printf '%s' "$out" | grep -c '^ready:')" "0:1"
sed -i.bak '$d' "$R/main/.claude/issue-workflow.sh"; rm -f "$R/main/.claude/issue-workflow.sh.bak"
ck 'not json'
eq "unreadable output fails closed" "$rc" 64
sed -i.bak '$d' "$R/main/.claude/issue-workflow.sh"; rm -f "$R/main/.claude/issue-workflow.sh.bak"
ck '[{"name":"CI / quality","bucket":"pass"},{"name":"s","bucket":"skipping"}]'
eq "all pass/skipping is ready" "$rc:$(printf '%s' "$out" | grep -c '^ready:')" "0:1"
rm "$T/checks"
out=$(bash "$DIR/merge-pr.sh" prep 7 2>&1); eq "no checks reported is ready" "$?:$(printf '%s' "$out" | grep -c '^ready:')" "0:1"

# #9: a failed check of a head prep replaces is no refusal; the pushed head's checks decide.
FAILCK='[{"name":"e2e","bucket":"cancel"}]'
echo e >e; q add e; q commit -qm e; q push -q origin main 2>/dev/null
ck "$FAILCK"
eq "behind + failed check: merges, pushes, then refuses" "$rc:$(printf '%s' "$out" | grep -c 'behind origin/main: merging'):$(printf '%s' "$out" | grep -c 'NOT READY #7')" "1:1:1"
git -C "$R/main" fetch -q origin
eq "behind + failed check: the merged head was pushed" "$(git -C "$R/main" merge-base --is-ancestor origin/main origin/feat/7-x && echo yes)" yes
ck "$FAILCK"
eq "up to date + failed check: refuses, no verify" "$rc:$(printf '%s' "$out" | grep -c 'CI: failed check(s): e2e'):$(printf '%s' "$out" | grep -c verify-ok)" "1:1:0"
ck '[{"name":"e2e","bucket":"pass"}]'
eq "up to date + passing check: ready" "$rc:$(printf '%s' "$out" | grep -c '^ready:')" "0:1"
echo f >f; q add f; q commit -qm f; q push -q origin main 2>/dev/null
touch "$T/stalehead"
ck '[{"name":"e2e","bucket":"pass"}]'
eq "pushed head not reported yet: WAIT, no ready line" "$rc:$(printf '%s' "$out" | grep -c 'WAIT #7: GitHub has not reported the pushed head'):$(printf '%s' "$out" | grep -c '^ready:')" "2:1:0"
# a rerun without a push still waits for the PR head to match (the WAIT above must not be skipped on the rerun)
ck '[{"name":"e2e","bucket":"pass"}]'
eq "rerun with a stale head still WAITs (no push this time)" "$rc:$(printf '%s' "$out" | grep -c 'has not reported the pushed head')" "2:1"
rm "$T/stalehead"
# a pushed head with fewer checks registered than the old head had: WAIT, and the rerun WAITs too (never a pass)
echo g2 >g2; q add g2; q commit -qm g2; q push -q origin main 2>/dev/null
printf '3\n1\n' >"$T/lenseq"
ck '[]'
eq "pushed head missing check names the old head had: WAIT" "$rc:$(printf '%s' "$out" | grep -c 'has not registered c1, c2 on the pushed head'):$(printf '%s' "$out" | grep -c '^ready:')" "2:1:0"
eq "#14 the record names the old head's checks" "$(sed -n 1p "$(git -C "$R/wt" rev-parse --absolute-git-dir)/prep-expect" | cut -d' ' -f3):$(tail -n +2 "$(git -C "$R/wt" rev-parse --absolute-git-dir)/prep-expect" | tr '\n' ' ')" "known:c0 c1 c2 "
printf '1\n' >"$T/lenseq"
ck '[]'
eq "rerun after that WAIT waits too" "$rc:$(printf '%s' "$out" | grep -c 'has not registered c1, c2')" "2:1"
printf '3\n' >"$T/lenseq"
ck '[]'
eq "all checks registered: past the guard" "$rc:$(printf '%s' "$out" | grep -c 'has not registered')" "0:0"
# #89: the CI settle asks GitHub's workflow runs, no workflow YAML is read. Checks of Actions are not expected by name
# (their run covers renamed jobs, matrix legs and `needs` jobs); a workflow file that ran on the old head and still exists
# must have a run on the pushed head (inside the window), and every run of the head must be completed.
mvmain() { echo "$1" >"$1"; q add "$1"; q commit -qm "$1"; q push -q origin main 2>/dev/null; }
wtgd=$(git -C "$R/wt" rev-parse --absolute-git-dir); mkdir -p "$T/runs"
run() { printf '{"path":"%s","status":"%s","name":"%s"}' "$1" "$2" "$3"; } # run <path> <status> <name>
runs() { local f=$1; shift; local IFS=,; printf '{"workflow_runs":[%s]}' "$*" >"$T/runs/$f"; } # runs <sha|any> <run JSON>...
mkdir -p .github/workflows; printf 'on: push\njobs:\n  c0:\n' >.github/workflows/ci.yml; q add .github; q commit -qm ci-wf; q push -q origin main 2>/dev/null
echo ci >"$T/ckwf"; printf '3\n1\n' >"$T/lenseq"; mvmain w1
ck '[]'
eq "#89 Actions checks are no expectation by name: a missing job name does not WAIT, none recorded" "$rc:$(printf '%s' "$out" | grep -c 'has not registered'):$(tail -n +2 "$wtgd/prep-expect" | wc -l | tr -d ' ')" "0:0:0"
rm -f "$T/ckwf" "$T/lenseq"
old=$(git -C "$R/origin.git" rev-parse refs/heads/feat/7-x)
runs "$old" "$(run .github/workflows/ci.yml@refs/pull/7/merge completed CI)" "$(run dynamic/pages/pages-build-deployment completed pages)" "$(run .github/workflows/gone.yml completed Gone)"
mvmain w2; ck '[]'; new=$(git -C "$R/wt" rev-parse HEAD)
eq "#89 a workflow that ran on the old head and still exists: WAIT until the pushed head has its run" "$rc:$(printf '%s' "$out" | grep -c '^WAIT #7: CI has not started .github/workflows/ci.yml on the pushed head yet (rerun prep)$')" "2:1"
eq "#89 ... the record names it with the pushed head, not a dynamic or removed workflow" "$(tr '\n' ' ' <"$wtgd/prep-expect-wf")" "$new .github/workflows/ci.yml "
ck '[]'
eq "#89 ... a rerun waits too" "$rc:$(printf '%s' "$out" | grep -c 'has not started')" "2:1"
runs "$new" "$(run .github/workflows/ci.yml in_progress CI)"; ck '[]'
eq "#89 a run that is not completed (jobs still to come: needs, matrix legs) is pending although its checks pass" "$rc:$(printf '%s' "$out" | grep -c '^WAIT #7: CI pending: workflow CI (in_progress) (rerun prep when it is done)$'):$(printf '%s' "$out" | grep -c '^ready:')" "2:1:0"
echo 'WF_NO_WAIT_CI=1' >>"$R/main/.claude/issue-workflow.sh"; ck '[]'; sed -i.bak '$d' "$R/main/.claude/issue-workflow.sh"
eq "#89 ... WF_NO_WAIT_CI=1 waits for no run" "$rc:$(printf '%s' "$out" | grep -c '^ready:')" "0:1"
echo 'WF_REQUIRED_CHECKS="e2e"' >>"$R/main/.claude/issue-workflow.sh"; ck '[{"name":"e2e","bucket":"pass"}]'; sed -i.bak '$d' "$R/main/.claude/issue-workflow.sh"
eq "#89 ... with WF_REQUIRED_CHECKS the named checks decide" "$rc:$(printf '%s' "$out" | grep -c '^ready:')" "0:1"
runs "$new" "$(run .github/workflows/ci.yml queued CI)" "$(run .github/workflows/lint.yml waiting Lint)"; ck '[]'
eq "#89 ... every open run is named with its status" "$rc:$(printf '%s' "$out" | grep -c 'CI pending: workflow CI (queued), Lint (waiting)')" "2:1"
{ printf '{"workflow_runs":[%s]}\n' "$(run .github/workflows/ci.yml completed CI)"; printf '{"workflow_runs":[%s]}\n' "$(run .github/workflows/e2e.yml in_progress E2E)"; } >"$T/runs/$new"; ck '[]'
eq "#89 ... a run on a later page counts (paginated)" "$rc:$(printf '%s' "$out" | grep -c 'CI pending: workflow E2E (in_progress)')" "2:1"
runs "$new" "$(run .github/workflows/ci.yml completed CI)"; ck '[]'
eq "#89 ... completed: ready" "$rc:$(printf '%s' "$out" | grep -c '^ready:')" "0:1"
touch "$T/runsfail"; ck '[]'
eq "#89 runs of the head unreadable: WAIT, never a pass" "$rc:$(printf '%s' "$out" | grep -c '^WAIT #7: cannot read the workflow runs of the head yet'):$(printf '%s' "$out" | grep -c '^ready:')" "2:1:0"
mvmain w3; ck '[]'
eq "#89 runs of the old head unreadable before the push: pushes, says so, records no workflow" "$rc:$(printf '%s' "$out" | grep -c 'workflow runs of the old head .* could not be read'):$(git -C "$R/origin.git" rev-parse refs/heads/feat/7-x | grep -c "$(git -C "$R/wt" rev-parse HEAD)"):$(tail -n +2 "$wtgd/prep-expect-wf" | wc -l | tr -d ' ')" "2:1:1:0"
rm -f "$T/runsfail"; ck '[]'
eq "#89 ... readable again, nothing expected: ready" "$rc:$(printf '%s' "$out" | grep -c '^ready:')" "0:1"
printf '0000000000000000000000000000000000000000\n.github/workflows/ci.yml\n' >"$wtgd/prep-expect-wf"; ck '[]'
eq "#89 a workflow record of another head is ignored" "$rc:$(printf '%s' "$out" | grep -c 'has not started')" "0:0"
rm -rf "$T/runs" "$R/main/.claude/issue-workflow.sh.bak"
rm -f "$T/lenseq"
# #48: a pushed, up-to-date head prep never verified (the lead ran part of the suite) is verified; a rerun skips it
(cd "$R/wt" && echo l1 >l1 && q add l1 && q commit -qm l1 && q push -q 2>/dev/null)
touch "$T/FAILVERIFY"
ck '[{"name":"e2e","bucket":"pass"}]'
eq "#48 up to date, pushed, unverified, verify fails: exit 64, no ready" "$rc:$(printf '%s' "$out" | grep -c 'verify failed on the head'):$(printf '%s' "$out" | grep -c '^ready:')" "64:1:0"
rm "$T/FAILVERIFY"
pushed=$(git -C "$R/origin.git" rev-parse refs/heads/feat/7-x)
ck '[{"name":"e2e","bucket":"pass"}]'
eq "#48 up to date, pushed, unverified: verifies, pushes nothing, ready" "$rc:$(printf '%s' "$out" | grep -c verify-ok):$(printf '%s' "$out" | grep -c 'nothing to push'):$(printf '%s' "$out" | grep -c '^ready:')" "0:1:1:1"
eq "#48 nothing pushed" "$(git -C "$R/origin.git" rev-parse refs/heads/feat/7-x)" "$pushed"
ck '[{"name":"e2e","bucket":"pass"}]'
eq "#48 rerun on the same head: no verify, says so" "$rc:$(printf '%s' "$out" | grep -c verify-ok):$(printf '%s' "$out" | grep -c "verified before by prep: $(git -C "$R/wt" rev-parse --short HEAD)")" "0:0:1"
(cd "$R/wt" && echo l2 >l2 && q add l2 && q commit -qm l2 && q push -q 2>/dev/null)
ck '[{"name":"e2e","bucket":"pass"}]'
eq "#48 a new commit on the head is verified again" "$rc:$(printf '%s' "$out" | grep -c verify-ok)" "0:1"
(cd "$R/wt" && echo l2b >l2b && q add l2b && q commit -qm l2b && q push -q 2>/dev/null)
touch "$T/mkcov"; ck '[{"name":"e2e","bucket":"pass"}]'; rm -f "$T/mkcov"
eq "#48 files verify itself creates do not block the record" "$rc:$(printf '%s' "$out" | grep -c 'not recorded'):$(cut -d' ' -f1 "$(git -C "$R/wt" rev-parse --absolute-git-dir)/prep-verified")" "0:0:$(git -C "$R/wt" rev-parse HEAD)"
ck '[{"name":"e2e","bucket":"pass"}]'
eq "#48 ... the rerun on the same head skips verify, its left-behind output is no dirt" "$rc:$(printf '%s' "$out" | grep -c 'verified before by prep'):$(printf '%s' "$out" | grep -c uncommitted)" "0:1:0"
(cd "$R/wt" && echo l2c >l2c && q add l2c && q commit -qm l2c && q push -q 2>/dev/null)
ck '[{"name":"e2e","bucket":"pass"}]'
eq "#79 ... nor on a new head (prep's own verify made it): verifies, ready" "$rc:$(printf '%s' "$out" | grep -c uncommitted):$(printf '%s' "$out" | grep -c verify-ok)" "0:0:1"
# #89: prep's own output is a content-bound record ("<blob hash> <path>", untracked files only, pruned on each verify)
pout="$wtgd/prep-output"
(cd "$R/wt" && echo l2u >l2u && q add l2u && q commit -qm l2u && q push -q 2>/dev/null)
touch "$T/mkuml"; ck '[{"name":"e2e","bucket":"pass"}]'; rm -f "$T/mkuml"
eq "#89 the record holds hash and raw path, also a non-ASCII one" "$(grep -c "^$(git -C "$R/wt" hash-object ü.out) ü.out$" "$pout"):$(grep -c "^$(git -C "$R/wt" hash-object cov.out) cov.out$" "$pout")" "1:1"
(cd "$R/wt" && echo l2v >l2v && q add l2v && q commit -qm l2v && q push -q 2>/dev/null)
ck '[{"name":"e2e","bucket":"pass"}]'
eq "#89 a non-ASCII file an earlier prep verify created is no dirt on a new head" "$rc:$(printf '%s' "$out" | grep -c uncommitted):$(printf '%s' "$out" | grep -c verify-ok)" "0:0:1"
echo edited >>"$R/wt/ü.out"; (cd "$R/wt" && echo l2w >l2w && q add l2w && q commit -qm l2w && q push -q 2>/dev/null)
ck '[{"name":"e2e","bucket":"pass"}]'
eq "#89 a recorded output edited since is dirt again" "$rc:$(printf '%s' "$out" | grep -c 'has uncommitted changes: ü.out:')" "1:1"
rm -f "$R/wt/ü.out"; ck '[{"name":"e2e","bucket":"pass"}]'
eq "#89 a removed output is pruned from the record by the next verify" "$rc:$(grep -c 'ü.out' "$pout")" "0:0"
echo "$(git -C "$R/wt" hash-object a) a" >>"$pout"; echo more >>"$R/wt/a"; echo "$(git -C "$R/wt" hash-object a) a" >>"$pout"
(cd "$R/wt" && echo l2x >l2x && git add l2x && q commit -qm l2x -- l2x && q push -q 2>/dev/null)
ck '[{"name":"e2e","bucket":"pass"}]'
eq "#89 a tracked path in the record is never exempt" "$rc:$(printf '%s' "$out" | grep -c 'has uncommitted changes: a:')" "1:1"
git -C "$R/wt" checkout -q -- a
echo p >"$R/wt/plain.out"; echo plain.out >>"$pout"
ck '[{"name":"e2e","bucket":"pass"}]'
eq "#89 a path-only line (record from before #89) exempts nothing" "$rc:$(printf '%s' "$out" | grep -c 'has uncommitted changes: plain.out:')" "1:1"
rm -f "$R/wt/plain.out"
# a recorded output the next verify rewrites with other bytes (a timestamped report) stays prep's own
touch "$T/mkts"
for i in 1 2; do (cd "$R/wt" && echo "l2y$i" >"l2y$i" && q add "l2y$i" && q commit -qm "l2y$i" && q push -q 2>/dev/null); ck '[{"name":"e2e","bucket":"pass"}]'; done
rm -f "$T/mkts"; (cd "$R/wt" && echo l2y3 >l2y3 && q add l2y3 && q commit -qm l2y3 && q push -q 2>/dev/null); ck '[{"name":"e2e","bucket":"pass"}]'
eq "#89 an output a later verify rewrote is still prep's own: no dirt on the next head, recorded with its new hash" "$rc:$(printf '%s' "$out" | grep -c uncommitted):$(grep -c "^$(git -C "$R/wt" hash-object ts.out) ts.out$" "$pout")" "0:0:1"
# ... also when that verify failed (a report written on failure): the rerun after the fix finds it prep's own
touch "$T/mktsfail"; (cd "$R/wt" && echo l2z1 >l2z1 && q add l2z1 && q commit -qm l2z1 && q push -q 2>/dev/null); ck '[{"name":"e2e","bucket":"pass"}]'; rm -f "$T/mktsfail"
eq "#89 a failed verify rewrote a recorded output: exit 64, recorded with its new hash" "$rc:$(grep -c "^$(git -C "$R/wt" hash-object ts.out) ts.out$" "$pout")" "64:1"
ck '[{"name":"e2e","bucket":"pass"}]'
eq "#89 ... the rerun verifies, no dirt" "$rc:$(printf '%s' "$out" | grep -c uncommitted):$(printf '%s' "$out" | grep -c verify-ok)" "0:0:1"
rm -f "$R/wt/ts.out" "$R/wt/cov.out"
# #79: a dirty worktree is refused before anything is merged, verified or pushed (main moves on first: prep would merge)
echo n1 >n1; q add n1; q commit -qm n1; q push -q origin main 2>/dev/null
wtgd=$(git -C "$R/wt" rev-parse --absolute-git-dir)
dirty() { # dirty <label> <expected path list>: prep refuses, nothing merged, pushed or recorded
  local h0 r0 v0 s0 e0
  h0=$(git -C "$R/wt" rev-parse HEAD); r0=$(git -C "$R/origin.git" rev-parse refs/heads/feat/7-x)
  v0=$(cat "$wtgd/prep-verified" 2>/dev/null); s0=$(cat "$wtgd/prep-seen" 2>/dev/null); e0=$(cat "$wtgd/prep-expect" 2>/dev/null)
  ck '[{"name":"e2e","bucket":"pass"}]'
  eq "#79 $1: NOT READY naming the paths" "$rc:$(printf '%s' "$out" | grep -c "^worktree .*/wt has uncommitted changes: $2: commit or discard them (or name a setup-made path in WF_DIRTY_OK_GLOBS), then rerun prep (nothing merged or pushed)$")" "1:1"
  eq "#79 $1: no verify, no merge, no push, no state written" "$(printf '%s' "$out" | grep -c 'verify-ok\|behind origin'):$(git -C "$R/wt" rev-parse HEAD):$(git -C "$R/origin.git" rev-parse refs/heads/feat/7-x):$(cat "$wtgd/prep-verified" 2>/dev/null)|$(cat "$wtgd/prep-seen" 2>/dev/null)|$(cat "$wtgd/prep-expect" 2>/dev/null)" "0:$h0:$r0:$v0|$s0|$e0"
}
echo more >>"$R/wt/a"; dirty "modified tracked file" a; git -C "$R/wt" checkout -q -- a
echo s >"$R/wt/s"; git -C "$R/wt" add s; dirty "staged-only new file" s; git -C "$R/wt" rm -q --cached s; rm "$R/wt/s"
rm "$R/wt/b"; dirty "deleted tracked file" b; git -C "$R/wt" checkout -q -- b
for i in 1 2 3 4 5 6 7; do : >"$R/wt/u$i"; done; dirty "untracked files, more than five" "u1, u2, u3, u4, u5 and 2 more"; rm "$R/wt"/u?
mkdir -p "$(git -C "$R/wt" rev-parse --git-common-dir)/info"; echo 'ign*' >>"$(git -C "$R/wt" rev-parse --git-common-dir)/info/exclude"; : >"$R/wt/ign1"
ck '[{"name":"e2e","bucket":"pass"}]'
eq "#79 a gitignored file is no dirt: merges, verifies, ready" "$rc:$(printf '%s' "$out" | grep -c 'behind origin/main: merging'):$(printf '%s' "$out" | grep -c verify-ok):$(printf '%s' "$out" | grep -c '^ready:')" "0:1:1:1"
rm -f "$R/wt/ign1"
# #79 D2: a verify that changes a tracked file is NOT READY before the push, nothing recorded
(cd "$R/wt" && echo l2d >l2d && q add l2d && q commit -qm l2d)
touch "$T/rewrite"; ck '[{"name":"e2e","bucket":"pass"}]'; rm -f "$T/rewrite"
eq "#79 a verify that changes a tracked file: NOT READY, nothing pushed or recorded" "$rc:$(printf '%s' "$out" | grep -c "^verify or build changed tracked files in .*/wt: a: the head is not the tree that passed"):$(git -C "$R/origin.git" rev-parse refs/heads/feat/7-x | grep -c "$(git -C "$R/wt" rev-parse HEAD)"):$(grep -c "$(git -C "$R/wt" rev-parse HEAD)" "$wtgd/prep-verified")" "1:1:0:0"
ck '[{"name":"e2e","bucket":"pass"}]'
eq "#79 ... the rerun refuses on the dirty worktree" "$rc:$(printf '%s' "$out" | grep -c 'has uncommitted changes: a:')" "1:1"
git -C "$R/wt" checkout -q -- a
# #79: a setup-made lockfile (WF_DIRTY_OK_GLOBS, default package-lock.json) is allowed and the same tree is not verified again
(cd "$R/wt" && echo '{}' >package-lock.json && q add package-lock.json && q commit -qm lock)
echo '{"x":1}' >"$R/wt/package-lock.json"
ck '[{"name":"e2e","bucket":"pass"}]'
eq "#79 a rewritten package-lock.json is allowed by default and recorded" "$rc:$(printf '%s' "$out" | grep -c verify-ok):$(printf '%s' "$out" | grep -c 'not recorded')" "0:1:0"
ck '[{"name":"e2e","bucket":"pass"}]'
eq "#48 ... the rerun on the same head and the same allowed change skips" "$(printf '%s' "$out" | grep -c verify-ok):$(printf '%s' "$out" | grep -c 'verified before by prep')" "0:1"
echo '{"x":2}' >"$R/wt/package-lock.json"
ck '[{"name":"e2e","bucket":"pass"}]'
eq "#48 ... another allowed change on the same head is verified again" "$(printf '%s' "$out" | grep -c verify-ok)" "1"
echo '{"x":3}' >"$R/wt/package-lock.json" # a new change: the head verified with the last one skips the check
echo 'WF_DIRTY_OK_GLOBS=()' >>"$R/main/.claude/issue-workflow.sh"
ck '[{"name":"e2e","bucket":"pass"}]'
eq "#79 WF_DIRTY_OK_GLOBS=() refuses the lockfile" "$rc:$(printf '%s' "$out" | grep -c 'has uncommitted changes: package-lock.json:')" "1:1"
sed -i.bak '$d' "$R/main/.claude/issue-workflow.sh"; rm -f "$R/main/.claude/issue-workflow.sh.bak"
git -C "$R/wt" checkout -q -- package-lock.json; echo y >"$R/wt/yarn.lock"
echo 'WF_DIRTY_OK_GLOBS=(yarn.lock)' >>"$R/main/.claude/issue-workflow.sh"
ck '[{"name":"e2e","bucket":"pass"}]'
eq "#79 a project glob is honoured" "$rc:$(printf '%s' "$out" | grep -c 'uncommitted')" "0:0"
sed -i.bak '$d' "$R/main/.claude/issue-workflow.sh"; rm -f "$R/main/.claude/issue-workflow.sh.bak" "$R/wt/yarn.lock"
# an allowed dirty tracked file the base also changes: restored before the merge (#132 review), merged, verified
(cd "$R/main" && echo a2 >a && q commit -qam a2 && q push -q origin main 2>/dev/null)
echo 'WF_DIRTY_OK_GLOBS=(a)' >>"$R/main/.claude/issue-workflow.sh"; echo local >>"$R/wt/a"
ck '[{"name":"e2e","bucket":"pass"}]'
eq "#79 an allowed dirty file the base also changes: restored, merged, verified" "$rc:$(printf '%s' "$out" | grep -c '^restored a before the merge (allowed local change; the base changes it)$'):$(printf '%s' "$out" | grep -c verify-ok):$(cat "$R/wt/a")" "0:1:1:a2"
sed -i.bak '$d' "$R/main/.claude/issue-workflow.sh"; rm -f "$R/main/.claude/issue-workflow.sh.bak"
# an allowed untracked file the base adds: git refuses to start the merge; prep says so (no "conflict")
(cd "$R/main" && echo base >newf && q add newf && q commit -qm newf && q push -q origin main 2>/dev/null)
echo 'WF_DIRTY_OK_GLOBS=(newf)' >>"$R/main/.claude/issue-workflow.sh"; echo local >"$R/wt/newf"
ck '[{"name":"e2e","bucket":"pass"}]'
eq "#79 an allowed untracked file the base merge would overwrite: exit 64, names it, no conflict route" "$rc:$(printf '%s' "$out" | grep -c 'git refused to start: error: The following untracked working tree files would be overwritten by merge: newf: restore or remove'):$(printf '%s' "$out" | grep -c 'merge conflict')" "64:1:0"
sed -i.bak '$d' "$R/main/.claude/issue-workflow.sh"; rm -f "$R/main/.claude/issue-workflow.sh.bak" "$R/wt/newf"
# changes wf_install makes are not blamed on verify; the rerun skips
(cd "$R/wt" && echo y >yarn.lock && q add yarn.lock && q commit -qm yarn && q push -q 2>/dev/null)
(cd "$R/main" && echo '{}' >package.json && q add package.json && q commit -qm pkg && q push -q origin main 2>/dev/null)
echo 'wf_install() { echo i >>yarn.lock; }' >>"$R/main/.claude/issue-workflow.sh"
ck '[{"name":"e2e","bucket":"pass"}]'
eq "#79 a committed file wf_install rewrote: NOT READY before verify, nothing pushed" "$rc:$(printf '%s' "$out" | grep -c 'wf_install changed tracked files in .*: yarn.lock: commit them'):$(printf '%s' "$out" | grep -c verify-ok):$(git -C "$R/origin.git" merge-base --is-ancestor origin/main refs/heads/feat/7-x 2>/dev/null; git -C "$R/origin.git" merge-base --is-ancestor refs/heads/main refs/heads/feat/7-x && echo pushed || echo not-pushed)" "1:1:0:not-pushed"
git -C "$R/wt" checkout -q -- yarn.lock; git -C "$R/wt" reset -q --hard HEAD^ # undo the local base merge
echo 'WF_DIRTY_OK_GLOBS=(yarn.lock)' >>"$R/main/.claude/issue-workflow.sh"
ck '[{"name":"e2e","bucket":"pass"}]'
eq "#79 ... allowed in WF_DIRTY_OK_GLOBS: verifies, ready" "$rc:$(printf '%s' "$out" | grep -c verify-ok):$(printf '%s' "$out" | grep -c '^ready:')" "0:1:1"
ck '[{"name":"e2e","bucket":"pass"}]'
eq "#79 ... the rerun skips" "$rc:$(printf '%s' "$out" | grep -c 'verified before by prep')" "0:1"
sed -i.bak '$d' "$R/main/.claude/issue-workflow.sh"; sed -i.bak '$d' "$R/main/.claude/issue-workflow.sh"; rm -f "$R/main/.claude/issue-workflow.sh.bak"; git -C "$R/wt" checkout -q -- yarn.lock
# #81 item 2: a verify that rewrites a tracked file and restores it (and runs git status itself) is not recorded
(cd "$R/wt" && echo l2e >l2e && q add l2e && q commit -qm l2e && q push -q 2>/dev/null)
touch -t 200001010000 "$R/wt/a"; git -C "$R/wt" status -s >/dev/null
touch "$T/restore"; ck '[{"name":"e2e","bucket":"pass"}]'; rm -f "$T/restore"
eq "#81 a tracked file rewritten and restored during verify: ready, not recorded" "$rc:$(printf '%s' "$out" | grep -c 'touched tracked files in .*this verify is not recorded'):$(printf '%s' "$out" | grep -c '^ready:')" "0:1:1"
ck '[{"name":"e2e","bucket":"pass"}]'
eq "#81 ... the next prep on the same head verifies again" "$(printf '%s' "$out" | grep -c verify-ok):$(printf '%s' "$out" | grep -c 'verified before')" "1:0"
# #14: no check reported on a young head while .github/workflows has workflows: WAIT; old head, no workflows or WF_NO_WAIT_CI: as before
mkdir -p "$R/wt/.github/workflows"; printf '# not before pull_request merges\non: [push, pull_request_review] # pull_request later\njobs:\n  r:\n    if: github.event_name == '"'pull_request'"' || github.event.pull_request.number\n' >"$R/wt/.github/workflows/rel.yml"
(cd "$R/wt" && q add .github && q commit -qm rel && q push -q 2>/dev/null)
rm -f "$T/checks"; out=$(bash "$DIR/merge-pr.sh" prep 7 2>&1); rc=$?
eq "#14 a workflow that never runs on PRs: no WAIT" "$rc:$(printf '%s' "$out" | grep -c '^ready:')" "0:1"
printf 'on: [pull_request]\n' >"$R/wt/.github/workflows/draft.yml"
(cd "$R/wt" && echo l5 >l5 && q add l5 && q commit -qm l5 && q push -q 2>/dev/null)
out=$(bash "$DIR/merge-pr.sh" prep 7 2>&1); rc=$?
eq "#79 an untracked pull_request workflow is dirt: NOT READY, nothing verified" "$rc:$(printf '%s' "$out" | grep -c 'has uncommitted changes: .github/workflows/draft.yml:'):$(printf '%s' "$out" | grep -c verify-ok)" "1:1:0"
printf 'on:\n  pull_request_target:\n' >"$R/wt/.github/workflows/draft.yml"
(cd "$R/wt" && q add .github && q commit -qm ci && q push -q 2>/dev/null)
out=$(bash "$DIR/merge-pr.sh" prep 7 2>&1); rc=$?
eq "#81 a pull_request_target workflow only on the PR head arms nothing (GitHub runs the base's copy)" "$rc:$(printf '%s' "$out" | grep -c '^ready:')" "0:1"
mkdir -p "$R/main/.github/workflows"; printf "'on':\n  - push\n  - \"pull_request_target\"\n" >"$R/main/.github/workflows/tgt.yml"
(cd "$R/main" && q add .github && q commit -qm tgt && q push -q origin main 2>/dev/null)
out=$(bash "$DIR/merge-pr.sh" prep 7 2>&1); rc=$?
eq "#81 the base's pull_request_target copy arms the no-check WAIT, named in it" "$rc:$(printf '%s' "$out" | grep -c 'no check registered on head .* yet although a workflow runs on pull_request_target (rerun prep)')" "2:1"
(cd "$R/main" && q rm -q .github/workflows/tgt.yml && q commit -qm notgt && q push -q origin main 2>/dev/null)
printf 'on: [pull_request]\n' >"$R/wt/.github/workflows/draft.yml"
(cd "$R/wt" && q add .github && q commit -qm ci2 && q push -q 2>/dev/null)
out=$(bash "$DIR/merge-pr.sh" prep 7 2>&1); rc=$?
eq "#14 fresh head (lead's push), no check, a pull_request workflow: WAIT" "$rc:$(printf '%s' "$out" | grep -c "WAIT #7: no check registered on head $(git -C "$R/wt" rev-parse --short HEAD) yet"):$(printf '%s' "$out" | grep -c '^ready:')" "2:1:0"
out=$(bash "$DIR/merge-pr.sh" prep 7 2>&1); rc=$?
eq "#14 ... a rerun inside the window waits too" "$rc" 2
touch "$T/namesfail"; out=$(bash "$DIR/merge-pr.sh" prep 7 2>&1); rc=$?
eq "#14 checks unreadable inside the window: WAIT with gh's reason, not a hard failure" "$rc:$(printf '%s' "$out" | grep -c 'cannot read the checks of the head yet'):$(printf '%s' "$out" | grep -c 'HTTP 502')" "2:1:1"
echo "$(git -C "$R/wt" rev-parse HEAD)" >"$(git -C "$R/wt" rev-parse --absolute-git-dir)/prep-seen"
out=$(bash "$DIR/merge-pr.sh" prep 7 2>&1); rc=$?
eq "#14 a prep-seen without a time restarts the window" "$rc:$(printf '%s' "$out" | grep -c 'no check registered on head')" "2:1"
seen_restart() { # seen_restart <label> <prep-seen content>: the window restarts at the run's time and the run WAITs
  local f t0 t1 st
  f="$(git -C "$R/wt" rev-parse --absolute-git-dir)/prep-seen"; printf '%s\n' "$2" >"$f"
  t0=$(date +%s); out=$(bash "$DIR/merge-pr.sh" prep 7 2>&1); rc=$?; t1=$(date +%s)
  read -r _ st <"$f"
  eq "$1" "$rc:$(printf '%s' "$out" | grep -c 'no check registered on head'):$(printf '%s' "$out" | grep -c 'integer expression'):$([ "$st" -ge "$t0" ] && [ "$st" -le "$t1" ] && echo in-run):$(cut -d' ' -f1 "$f")" "2:1:0:in-run:$(git -C "$R/wt" rev-parse HEAD)"
}
seen_restart "#14 a prep-seen time in the future restarts the window" "$(git -C "$R/wt" rev-parse HEAD) 9999999999"
seen_restart "#81 a prep-seen time of 20 digits restarts the window" "$(git -C "$R/wt" rev-parse HEAD) 99999999999999999999"
seen_restart "#81 a prep-seen time of 13 digits restarts the window" "$(git -C "$R/wt" rev-parse HEAD) 1000000000000"
seen_restart "#81 a prep-seen time that is not digits restarts the window" "$(git -C "$R/wt" rev-parse HEAD) 12ab"
seen_restart "#81 a prep-seen of another head restarts the window" "0000000000000000000000000000000000000000 $(($(date +%s) - 700))"
rm -f "$(git -C "$R/wt" rev-parse --absolute-git-dir)/prep-seen"
seen_restart "#81 a missing prep-seen starts the window" ""
echo 'WF_NO_WAIT_CI=1' >>"$R/main/.claude/issue-workflow.sh"
out=$(bash "$DIR/merge-pr.sh" prep 7 2>&1); rc=$?
sed -i.bak '$d' "$R/main/.claude/issue-workflow.sh"; rm -f "$R/main/.claude/issue-workflow.sh.bak"
eq "#14 ... WF_NO_WAIT_CI=1: no WAIT" "$rc:$(printf '%s' "$out" | grep -c '^ready:')" "0:1"
(cd "$R/wt" && echo l4 >l4 && q add l4 && GIT_COMMITTER_DATE="@$(($(date +%s) - 3600)) +0000" q commit -qm l4 && q push -q 2>/dev/null)
out=$(bash "$DIR/merge-pr.sh" prep 7 2>&1); rc=$?
eq "#14 an old commit pushed just now: the window starts when prep first sees it" "$rc:$(printf '%s' "$out" | grep -c 'no check registered on head')" "2:1"
echo "$(git -C "$R/wt" rev-parse HEAD) $(($(date +%s) - 700))" >"$(git -C "$R/wt" rev-parse --absolute-git-dir)/prep-seen"
out=$(bash "$DIR/merge-pr.sh" prep 7 2>&1); rc=$?
eq "#14 seen more than 10 min ago, no check: ready as before" "$rc:$(printf '%s' "$out" | grep -c '^ready:')" "0:1"
echo m1 >m1; q add m1; q commit -qm m1; q push -q origin main 2>/dev/null
touch "$T/namesfail"; out=$(bash "$DIR/merge-pr.sh" prep 7 2>&1); rc=$?
eq "#14 old head's checks unreadable before the push: pushes, records unknown, no-check WAIT still applies" "$rc:$(sed -n 1p "$(git -C "$R/wt" rev-parse --absolute-git-dir)/prep-expect" | cut -d' ' -f3):$(printf '%s' "$out" | grep -c 'no check registered on head')" "2:unknown:1"
(cd "$R/wt" && q rm -rq .github && q commit -qm noci && q push -q 2>/dev/null)
out=$(bash "$DIR/merge-pr.sh" prep 7 2>&1); rc=$?
eq "#14 no workflow files: no check reads as ready" "$rc:$(printf '%s' "$out" | grep -c '^ready:')" "0:1"
# remote head ahead of the worktree (gh pr update-branch): fast-forward instead of a failed push
git clone -q "$R/origin.git" "$R/other" 2>/dev/null; git -C "$R/other" checkout -q feat/7-x
echo g >"$R/other/g"; q -C "$R/other" add g; q -C "$R/other" commit -qm g; q -C "$R/other" push -q origin feat/7-x 2>/dev/null
ck '[{"name":"e2e","bucket":"pass"}]'
eq "remote ahead: fast-forwards and is ready" "$rc:$(printf '%s' "$out" | grep -c '^ready:'):$([ -f "$R/wt/g" ] && echo ff)" "0:1:ff"
# diverged: local commit and a different remote commit
(cd "$R/wt" && echo h >h && q add h && q commit -qm h)
echo i >"$R/other/i"; q -C "$R/other" add i; q -C "$R/other" commit -qm i; q -C "$R/other" push -q origin feat/7-x 2>/dev/null
bash "$DIR/merge-pr.sh" prep 7 >"$T/o" 2>&1; rc=$?
eq "diverged: exit 64, names the cause, nothing pushed" "$rc:$(grep -c 'have diverged' "$T/o"):$(git -C "$R/origin.git" rev-parse refs/heads/feat/7-x | cut -c1-7)" "64:1:$(git -C "$R/other" rev-parse --short=7 HEAD)"
git -C "$R/wt" fetch -q origin; git -C "$R/wt" reset -q --hard origin/feat/7-x
rm -rf "$R/other"; rm -f "$T/checks"

# #11 item 4: prep warns when the coordinator stands in the PR's worktree
out=$(cd "$R/wt" && bash "$DIR/merge-pr.sh" prep 7 2>&1)
eq "prep warns about a cwd inside the PR worktree" "$(printf '%s' "$out" | grep -c "WARN: cwd is the PR's worktree")" 1
out=$(cd "$R/main" && bash "$DIR/merge-pr.sh" prep 7 2>&1)
eq "prep: no warning from the main checkout" "$(printf '%s' "$out" | grep -c "WARN: cwd")" 0

# M1: a conflict aborts the merge and leaves the worktree clean.
echo d >d; q add d; q commit -qm d; q push -q origin main 2>/dev/null
(cd "$R/wt" && echo conflict >d && q add d && q commit -qm d2 && q push -q 2>/dev/null)
bash "$DIR/merge-pr.sh" prep 7 >/dev/null 2>&1; rc=$?
eq "conflict aborts the merge" "$rc:$(git -C "$R/wt" rev-parse -q --verify MERGE_HEAD >/dev/null && echo mid || echo clean)" "64:clean"

# #15: a conflict limited to WF_REGEN_GLOBS is resolved by the base's version plus wf_regen; anything else aborts as M1.
# Start from the M1 state resolved: the PR head contains main, so each case below makes exactly one new conflict.
(cd "$R/wt" && q merge -q -X theirs --no-edit origin/main >/dev/null 2>&1 && q push -q 2>/dev/null)
CFG="$R/main/.claude/issue-workflow.sh"; cp "$CFG" "$T/cfg.orig"
regen_cfg() { cp "$T/cfg.orig" "$CFG"; cat >>"$CFG" <<'CFGEOF'
WF_REGEN_GLOBS=('snap/**')
wf_regen() { echo "$*" >>"$T/regen.log"; [ ! -f "$T/regenfail" ] || return 1; [ ! -f "$T/regenout" ] || echo x >>a
  [ ! -f "$T/regennew" ] || echo n >snap/new.png; [ ! -f "$T/regenstray" ] || echo s >stray.txt
  [ -f "$T/regennoop" ] || for f; do echo "regen $(cat "$f")" >"$f"; done
  [ ! -f "$T/regencommit" ] || { echo y >>a; git commit -qam self; }
  [ ! -f "$T/regenlock" ] || echo again >>package-lock.json; [ ! -f "$T/regenrestore" ] || git checkout -q -- package-lock.json; }
wf_install() { echo install >>"$T/regen.log"; [ ! -f "$T/lockrw" ] || echo rw >>package-lock.json; }
CFGEOF
}
k=0
conflict() { # conflict <path>...: main and the PR head both change each path differently
  k=$((k + 1)); local p
  for p; do mkdir -p "$R/main/$(dirname "$p")"; echo "main-$k" >"$R/main/$p"; done
  q -C "$R/main" add -A -- "$@"; q -C "$R/main" commit -qm "main $k"; q -C "$R/main" push -q origin main 2>/dev/null
  for p; do mkdir -p "$R/wt/$(dirname "$p")"; echo "wt-$k" >"$R/wt/$p"; done
  (cd "$R/wt" && q add -A -- "$@" && q commit -qm "wt $k" && q push -q 2>/dev/null)
  git -C "$R/main" fetch -q origin; pushed_before=$(git -C "$R/main" rev-parse origin/feat/7-x); head_before=$(git -C "$R/wt" rev-parse HEAD)
}
rp() { rm -f "$T/regen.log"; out=$(cd "$R/main" && bash "$DIR/merge-pr.sh" prep 7 2>&1); rc=$?; git -C "$R/main" fetch -q origin; }
clean_state() { git -C "$R/wt" rev-parse -q --verify MERGE_HEAD >/dev/null && echo mid || echo clean; }
pushed() { [ "$(git -C "$R/main" rev-parse origin/feat/7-x)" = "$pushed_before" ] && echo no || echo yes; }
unpushed_reset() { # resolve to main's side by hand (also a modify/delete) and push, so the next case starts up to date
  (cd "$R/wt" && { q merge -q -X theirs --no-edit origin/main >/dev/null 2>&1 || { git checkout -q origin/main -- . && q commit -qm resolve; }; } && q push -q 2>/dev/null); }

# default config (no WF_REGEN_GLOBS, no wf_regen): a PNG-only conflict aborts as today
conflict snap/a.png; rp
eq "regen off: conflict aborts as today" "$rc:$(clean_state):$(printf '%s' "$out" | grep -c 'merge conflict with origin/main'):$(pushed)" "64:clean:1:no"
unpushed_reset

regen_cfg
# the worktree was set up before (#132: once per worktree): the installs below are the ones a base change brings
(cd "$R/main" && . "$DIR/lib.sh" && wf_load && wf_setup_worktree "$R/wt" >/dev/null)
conflict snap/a.png snap/b.png; rp
eq "regen: prep goes on and is ready" "$rc:$(printf '%s' "$out" | grep -c '^ready:')" "0:1"
eq "regen: names the regenerated files" "$(printf '%s' "$out" | grep -c '^regenerated after a conflict limited to WF_REGEN_GLOBS: snap/a.png snap/b.png$')" 1
eq "regen: wf_regen got the conflicted paths" "$(cat "$T/regen.log")" "snap/a.png snap/b.png"
eq "regen: wf_regen started from the base's version" "$(git -C "$R/wt" show HEAD:snap/a.png)" "regen main-$k"
eq "regen: a merge commit then one regenerate commit" "$(git -C "$R/wt" log -1 --format=%p HEAD~1 | wc -w | tr -d ' '):$(git -C "$R/wt" log -1 --format=%s)" "2:chore: regenerate snap/a.png snap/b.png after merging origin/main (merge-pr.sh prep)"
eq "regen: verified and pushed" "$(printf '%s' "$out" | grep -c verify-ok):$(git -C "$R/main" rev-parse origin/feat/7-x)" "1:$(git -C "$R/wt" rev-parse HEAD)"
rp; eq "regen: a rerun is up to date, no second regen" "$rc:$([ -f "$T/regen.log" ] && echo ran || echo none)" "0:none"

# a conflict outside the globs too: abort as today, wf_regen never runs
conflict snap/a.png d; rp
eq "regen: a conflict outside the globs aborts" "$rc:$(clean_state):$([ -f "$T/regen.log" ] && echo ran || echo none):$(pushed)" "64:clean:none:no"
unpushed_reset

# wf_regen fails: merge undone, nothing pushed
conflict snap/a.png; touch "$T/regenfail" "$T/regennew"; rp; rm -f "$T/regenfail" "$T/regennew"
eq "regen fails: dies naming the hook, head reset, nothing pushed" "$rc:$(printf '%s' "$out" | grep -c 'wf_regen failed'):$(git -C "$R/wt" rev-parse HEAD):$(pushed)" "64:1:$head_before:no"
eq "regen fails: tree clean, no stray new baseline" "$(git -C "$R/wt" status --porcelain)" ""
unpushed_reset

# wf_regen touches a tracked file outside the globs: reset, named
conflict snap/a.png; touch "$T/regenout"; rp; rm -f "$T/regenout"
eq "regen writes outside the globs: dies naming the file, head reset" "$rc:$(printf '%s' "$out" | grep -c 'outside WF_REGEN_GLOBS: a'):$(git -C "$R/wt" rev-parse HEAD):$(pushed)" "64:1:$head_before:no"
eq "regen writes outside the globs: tree clean" "$(git -C "$R/wt" status --porcelain --untracked-files=no)" ""
unpushed_reset

# a new baseline inside the globs is committed, an untracked file outside them is left alone
conflict snap/a.png; touch "$T/regennew" "$T/regenstray"; rp; rm -f "$T/regennew" "$T/regenstray"
eq "regen: new baseline committed, stray file left untracked" "$rc:$(git -C "$R/wt" ls-files snap/new.png):$(git -C "$R/wt" status --porcelain)" "0:snap/new.png:?? stray.txt"
rm -f "$R/wt/stray.txt"

# wf_regen changes nothing: the merge commit alone
conflict snap/a.png; touch "$T/regennoop"; rp; rm -f "$T/regennoop"
eq "regen no-op: only the merge commit" "$rc:$(git -C "$R/wt" log -1 --format=%p HEAD | wc -w | tr -d ' '):$(git -C "$R/wt" show HEAD:snap/a.png)" "0:2:main-$k"

# modify/delete on a glob path (no base version): abort as today
k=$((k + 1)); echo "main-$k" >"$R/main/snap/a.png"; q -C "$R/main" commit -qam "main $k"; q -C "$R/main" push -q origin main 2>/dev/null
(cd "$R/wt" && q rm -q snap/a.png && q commit -qm "wt $k" && q push -q 2>/dev/null)
git -C "$R/main" fetch -q origin; pushed_before=$(git -C "$R/main" rev-parse origin/feat/7-x); rp
eq "regen: a delete on one side aborts as today" "$rc:$(clean_state):$([ -f "$T/regen.log" ] && echo ran || echo none):$(pushed)" "64:clean:none:no"
unpushed_reset

# tracked local changes in the worktree: #86's dirty-worktree refusal stops prep before the merge (local change kept);
# a WF_DIRTY_OK_GLOBS file passes that refusal, and regen then stays out (its reset must never drop it) and says why
conflict snap/a.png; echo local >>"$R/wt/b"; rp
eq "regen: a dirty worktree is refused before the merge, local change kept" "$rc:$([ -f "$T/regen.log" ] && echo ran || echo none):$(git -C "$R/wt" diff --name-only):$(clean_state):$(printf '%s' "$out" | grep -c 'has uncommitted changes: b')" "1:none:b:clean:1"
git -C "$R/wt" checkout -q -- b
echo "WF_DIRTY_OK_GLOBS=(b)" >>"$CFG"; echo local >>"$R/wt/b"; rp
eq "regen: an allowed dirty file aborts as today, local change kept" "$rc:$([ -f "$T/regen.log" ] && echo ran || echo none):$(git -C "$R/wt" diff --name-only)" "64:none:b"
eq "regen: the allowed dirty file is named as the reason" "$(printf '%s' "$out" | grep -c 'regen skipped: tracked local changes')" 1
git -C "$R/wt" checkout -q -- b; unpushed_reset
conflict snap/a.png d; echo local >>"$R/wt/b"; rp
eq "regen: no skip note when the conflict is outside the globs anyway" "$rc:$(printf '%s' "$out" | grep -c 'regen skipped')" "64:0"
git -C "$R/wt" checkout -q -- b; unpushed_reset; regen_cfg

# an untracked file inside the globs from before prep (a local --update-snapshots run): never deleted, never committed.
# A stray one is refused before the merge (#86); one an earlier prep verify left (prep-output) passes that, and regen stays out.
conflict snap/a.png; echo mine >"$R/wt/snap/local.png"; rp
eq "regen: an untracked glob file before prep is refused, file kept" "$rc:$([ -f "$T/regen.log" ] && echo ran || echo none):$(cat "$R/wt/snap/local.png"):$(clean_state)" "1:none:mine:clean"
pout="$(cd "$R/wt" && git rev-parse --absolute-git-dir)/prep-output"; cp "$pout" "$T/pout.bak" 2>/dev/null || : >"$T/pout.bak"
echo "$(git -C "$R/wt" hash-object snap/local.png) snap/local.png" >>"$pout"; rp
eq "regen: an earlier verify's untracked glob file aborts as today, file kept" "$rc:$([ -f "$T/regen.log" ] && echo ran || echo none):$(cat "$R/wt/snap/local.png"):$(printf '%s' "$out" | grep -c 'regen skipped: untracked files inside WF_REGEN_GLOBS: snap/local.png')" "64:none:mine:1"
cp "$T/pout.bak" "$pout"; rm -f "$R/wt/snap/local.png"; unpushed_reset
conflict snap/a.png; echo mine >"$R/wt/snap/ü local.png"; rp
eq "regen: a non-ASCII untracked glob file is seen too" "$rc:$([ -f "$T/regen.log" ] && echo ran || echo none):$(cat "$R/wt/snap/ü local.png")" "1:none:mine"
rm -f "$R/wt/snap/ü local.png"; unpushed_reset

# wf_regen commits by itself: undone, nothing pushed
conflict snap/a.png; touch "$T/regencommit"; rp; rm -f "$T/regencommit"
eq "regen commits by itself: dies, head reset, nothing pushed" "$rc:$(printf '%s' "$out" | grep -c 'wf_regen moved HEAD'):$(git -C "$R/wt" rev-parse HEAD):$(pushed)" "64:1:$head_before:no"
unpushed_reset

# the base brings a package.json change: wf_install runs before wf_regen, once; a lockfile it rewrites is not wf_regen's
# change and is not committed (as after prep's own install)
basedep() { k=$((k + 1)); echo "main-$k" >"$R/main/snap/a.png"; echo "{\"v\":$k}" >"$R/main/package.json"; echo "lock $k" >"$R/main/package-lock.json"
  q -C "$R/main" add -A; q -C "$R/main" commit -qm "main $k"; q -C "$R/main" push -q origin main 2>/dev/null
  echo "wt-$k" >"$R/wt/snap/a.png"; (cd "$R/wt" && q commit -qam "wt $k" && q push -q 2>/dev/null)
  git -C "$R/main" fetch -q origin; pushed_before=$(git -C "$R/main" rev-parse origin/feat/7-x); head_before=$(git -C "$R/wt" rev-parse HEAD); }
# #79's case above committed a lockfile on the PR branch only: drop it, so the base's new one merges cleanly
(cd "$R/wt" && q rm -q --ignore-unmatch package-lock.json && q commit -qm "drop lock" && q push -q 2>/dev/null)
basedep; touch "$T/lockrw"; rp; rm -f "$T/lockrw"
eq "regen: wf_install before wf_regen, once" "$rc:$(tr '\n' ' ' <"$T/regen.log")" "0:install snap/a.png "
eq "regen: the install's lockfile rewrite stays uncommitted" "$(git -C "$R/wt" show HEAD:package-lock.json):$(git -C "$R/wt" diff --name-only)" "lock $k:package-lock.json"
git -C "$R/wt" checkout -q -- package-lock.json
# that install's rewrite outside WF_DIRTY_OK_GLOBS: NOT READY as after prep's own install (#86), nothing pushed
echo "WF_DIRTY_OK_GLOBS=()" >>"$CFG"; basedep; touch "$T/lockrw"; rp; rm -f "$T/lockrw"
eq "regen: the install's rewrite outside WF_DIRTY_OK_GLOBS is NOT READY" "$rc:$(printf '%s' "$out" | grep -c 'wf_install changed tracked files in .*: package-lock.json'):$(pushed)" "1:1:no"
git -C "$R/wt" checkout -q -- package-lock.json; git -C "$R/wt" reset -q --hard "$head_before"; regen_cfg
# wf_regen fails after that install: undone, and the dependencies are installed again for the pre-merge tree
basedep; touch "$T/regenfail"; rp; rm -f "$T/regenfail"
eq "regen fails after an install: reinstalled for the reset tree" "$rc:$(tr '\n' ' ' <"$T/regen.log"):$(git -C "$R/wt" rev-parse HEAD)" "64:install snap/a.png install :$head_before"
unpushed_reset
# #89: the reinstall in undo rewrites a tracked lockfile: undo still leaves the exact pre-merge tree, so a rerun can regen
basedep; touch "$T/regenfail" "$T/lockrw"; rp; rm -f "$T/regenfail" "$T/lockrw"
eq "#89 regen fails, the reinstall rewrote the lockfile: tree clean at the pre-merge head" "$rc:$(git -C "$R/wt" status --porcelain --untracked-files=no):$(git -C "$R/wt" rev-parse HEAD)" "64::$head_before"
rp; eq "#89 ... the rerun regenerates" "$rc:$(printf '%s' "$out" | grep -c '^regenerated after a conflict')" "0:1"
git -C "$R/wt" checkout -q -- package-lock.json 2>/dev/null; unpushed_reset
# #89: the outside-globs guard compares content: wf_regen changing (or restoring) a file the install dirtied is refused
for c in regenlock regenrestore; do
  basedep; touch "$T/lockrw" "$T/$c"; rp; rm -f "$T/lockrw" "$T/$c"
  eq "#89 $c: wf_regen changed a file the install dirtied: refused, undone, nothing pushed" "$rc:$(printf '%s' "$out" | grep -c 'wf_regen changed files outside WF_REGEN_GLOBS: package-lock.json'):$(git -C "$R/wt" rev-parse HEAD):$(pushed):$(git -C "$R/wt" status --porcelain --untracked-files=no)" "64:1:$head_before:no:"
  unpushed_reset
done
cp "$T/cfg.orig" "$CFG"

# I4: after, invoked from the PR worktree, acts on the main checkout.
git -C "$R/wt" rev-parse HEAD >"$OIDFILE" # the PR head GitHub merged
out=$(cd "$R/wt" && bash "$DIR/merge-pr.sh" after 7 "done" 2>&1)
eq "after runs in the main checkout" "$(printf '%s' "$out" | grep -o 'after-merge in main on main')" "after-merge in main on main"

# #41: after sweeps finished work. From inside the PR worktree it is the current directory: kept; the main checkout's
# own run removes it and its branches. A sweep that cannot run (gh down) never fails after.
eq "after hands the hook the coordinator's directory (WF_KEEP_CWD)" "$(printf '%s' "$out" | grep -o 'keep=.*')" "keep=$(cd "$R/wt" && pwd -P)"
eq "after kept the worktree it ran in" "$(printf '%s' "$out" | grep -c "kept .*/wt (feat/7-x): current directory")" 1
eq "after: keeping the cwd worktree is not a sweep failure" "$(printf '%s' "$out" | grep -c WARN)" 0
eq "after: remote head branch deleted although the worktree stays" "$(printf '%s' "$out" | grep -c '^deleted remote branch origin/feat/7-x')" 1
eq "after keeps the cwd worktree on disk" "$([ -d "$R/wt" ] && echo yes)" yes
touch "$T/ghfail"
out=$(cd "$R/main" && bash "$DIR/merge-pr.sh" after 7 "done" 2>&1); rc=$?
eq "failing sweep does not fail after" "$rc" 0
eq "failing sweep is reported" "$(printf '%s' "$out" | grep -c 'cannot look up the PR')" 1
eq "failing sweep kept the worktree" "$([ -d "$R/wt" ] && echo yes)" yes
rm "$T/ghfail"
out=$(cd "$R/main" && bash "$DIR/merge-pr.sh" after 7 "done" 2>&1); rc=$?
eq "after from the main checkout removes the PR worktree" "$rc:$([ -d "$R/wt" ] && echo yes || echo no)" "0:no"
eq "after removed the local branch" "$(git -C "$R/main" show-ref --verify -q refs/heads/feat/7-x && echo yes || echo no)" no
eq "remote head branch is gone" "$(git -C "$R/main" ls-remote --exit-code --heads origin feat/7-x >/dev/null 2>&1 && echo yes || echo no)" no
eq "after prints one line per removal" "$(printf '%s' "$out" | grep -c '^removed worktree\|^removed branch')" 2
# #11 item 4: a hook that removes the coordinator's directory: warned, exit code unchanged
mkdir "$R/main/scr"
out=$(cd "$R/main/scr" && WF_TEST_RM="$R/main/scr" bash "$DIR/merge-pr.sh" after 7 "done" 2>&1); rc=$?
eq "after warns when its cwd was removed, exit unchanged" "$rc:$(printf '%s' "$out" | grep -c "WARN: your working directory .*scr was removed during after: cd .*main")" "0:1"
# the sweep subcommand: dry run changes nothing
eq "sweep rejects other flags" "$(bash "$DIR/merge-pr.sh" sweep --nope >/dev/null 2>&1; echo $?)" 64
eq "sweep --dry-run via merge-pr.sh" "$(cd "$R/main" && bash "$DIR/merge-pr.sh" sweep --dry-run 2>&1 | grep -c 'dry run')" 1

# holds (docs/contract.md): on-hold on the PR or on an issue it closes refuses the merge, with the default list and with
# a config that sets its own list without it (a board client sets the label, the repo's config cannot drop it)
prep() { (cd "$R/main" && bash "$DIR/merge-pr.sh" prep 7 2>&1); }
held() { rm -f "$T/prlabels" "$T/ilabels" "$T/prbody"; "$@"; out=$(prep); rc=$?; rm -f "$T/prlabels" "$T/ilabels" "$T/prbody"; }
held eval 'echo "[{\"name\":\"on-hold\"}]" >"$T/prlabels"'
eq "prep refuses a PR labelled on-hold" "$rc:$(printf '%s' "$out" | grep -c '^hold: PR label on-hold$')" "1:1"
held eval 'echo on-hold >"$T/ilabels"'
eq "prep refuses when the closed issue is on-hold" "$rc:$(printf '%s' "$out" | grep -c '^hold: issue #70 label on-hold$')" "1:1"
echo 'WF_HOLD_LABELS="do-not-merge"' >>"$R/main/.claude/issue-workflow.sh"
held eval 'echo on-hold >"$T/ilabels"'
eq "on-hold holds also when the config's own list leaves it out" "$rc:$(printf '%s' "$out" | grep -c '^hold: issue #70 label on-hold$')" "1:1"
held eval 'echo do-not-merge >"$T/ilabels"'
eq "the config's own hold label still holds" "$rc:$(printf '%s' "$out" | grep -c '^hold: issue #70 label do-not-merge$')" "1:1"
held eval 'echo on-hold >"$T/ilabels"; printf "Fixes other/lib#70\\nCloses #71\\n" >"$T/prbody"'
eq "#145: on-hold on local #70 does not hold a PR that closes other/lib#70" "$(printf '%s' "$out" | grep -c 'hold: issue #70')" 0
held eval 'echo ready >"$T/ilabels"'
sed -i.bak '/^WF_HOLD_LABELS="do-not-merge"$/d' "$R/main/.claude/issue-workflow.sh"; rm -f "$R/main/.claude/issue-workflow.sh.bak"
eq "no hold label: prep goes past the refusals" "$(printf '%s' "$out" | grep -c 'NOT READY')" 0
# a sprint member's PR must close its tracker too (else the tracker stays open after the sprint); only a `sprint` issue is looked up
sprintlist() { jq -nc --arg b "$1" '[{number: 90, body: $b}]' >"$T/sprintlist"; }
tbody() { printf '<!-- sprint-tracker -->\nIntegration branch: `next`\n\n| Issue | State | PRs |\n|---|---|---|\n| #70 Alpha | %s | #5 |\n' "$1"; }
sprintlist "$(tbody passt)"
held eval 'echo sprint >"$T/ilabels"'
eq "sprint member, tracker not in the body: refused, naming the fix" "$rc:$(printf '%s' "$out" | grep -c "^PR closes sprint member #70 but not its tracker #90: add 'Closes #90'$")" "1:1"
held eval 'echo sprint >"$T/ilabels"; printf "Closes #70\nCloses #90\n" >"$T/prbody"'
eq "sprint member, tracker in the body: no sprint refusal" "$(printf '%s' "$out" | grep -c 'its tracker')" 0
sprintlist "$(tbody '`dropped`')"
held eval 'echo sprint >"$T/ilabels"'
eq "a dropped member needs no tracker line" "$(printf '%s' "$out" | grep -c 'its tracker')" 0
sprintlist "$(tbody 'dropped (reverted)')"
held eval 'echo sprint >"$T/ilabels"'
eq "a state that only starts with dropped is not dropped: refused" "$rc:$(printf '%s' "$out" | grep -c 'its tracker #90')" "1:1"
sprintlist "$(tbody passt)"
held eval 'echo ready >"$T/ilabels"'
: >"$T/gh.log"; held eval 'echo ready >"$T/ilabels"'
eq "no sprint label: no sprint lookup at all" "$(grep -c 'issue list --label sprint' "$T/gh.log")" 0
touch "$T/sprintfail"
held eval 'echo sprint >"$T/ilabels"'
eq "tracker lookup fails: prep stops (fail closed)" "$rc:$(printf '%s' "$out" | grep -c 'cannot check the sprint tracker of #70')" "64:1"
rm -f "$T/sprintfail" "$T/sprintlist"
# fix rounds (rounds.sh, subagent mode): a round in flight refuses the merge; without markers nothing changes (the cases above)
RL="$T/issue-logs/acme/widgets"; mkdir -p "$RL"
rprep() { out=$(cd "$R/main" && WF_REPO=acme/widgets bash "$DIR/merge-pr.sh" prep 7 2>&1); rc=$?; }
rmark() { printf -- '- 2026-11-28T00:00Z %s\n' "$2" >>"$RL/$1.md"; }
rprep; eq "no round marker: prep goes past the refusals" "$(printf '%s' "$out" | grep -c 'NOT READY')" 0
rmark 70 "fix round 1 done: 3 fixed"
rprep; eq "worker free text about rounds refuses nothing" "$(printf '%s' "$out" | grep -c 'NOT READY')" 0
rmark 70 "round: fix 1 started abc1234 pr=6"
rprep; eq "a round of the issue's earlier PR refuses nothing" "$(printf '%s' "$out" | grep -c 'NOT READY')" 0
rmark 70 "round: fix 1 started abc1234 pr=7"
rprep; eq "prep refuses a fix round that was started and not reviewed" "$rc:$(printf '%s' "$out" | grep -c '^review: fix round 1 of #70 is still in flight (no FIXED recorded)')" "1:1"
eq "its text offers no unconditional delta skipped" "$(printf '%s' "$out" | grep -c 'delta skipped')" 0
eq "... and points to plan.sh" "$(printf '%s' "$out" | grep -c 'is still in flight.*run plan.sh')" 1
rmark 70 "round: fix 1 settled def5678 pr=7"
rprep; eq "prep refuses a settled fix round without its delta-review" "$rc:$(printf '%s' "$out" | grep -c '^review: fix round 1 (settled) of #70 has no delta-review yet')" "1:1"
rmark 70 "round: delta 1 settled open=0 pr=7"
rprep; eq "the delta marker lets prep on" "$(printf '%s' "$out" | grep -c 'NOT READY')" 0
rm -f "$RL/70.md"; printf 'Closes #70\nCloses #71\n' >"$T/prbody"; rmark 71 "round: fix 1 settled def5678"
rprep; rm -f "$T/prbody"
eq "a batch PR: a round on the second issue's log refuses too" "$rc:$(printf '%s' "$out" | grep -c '^review: fix round 1 (settled) of #70 #71 has no delta-review yet')" "1:1"
rm -f "$RL/71.md"
out=$(cd "$R/main" && WF_REPO=nope bash "$DIR/merge-pr.sh" prep 7 2>&1); rc=$?
eq "a round state that cannot be read refuses (fail closed)" "$rc:$(printf '%s' "$out" | grep -c '^review: cannot read the fix rounds of PR #7')" "1:1"
# a PR that closes no issue: `No-issue: <reason>` or a line-leading `Part of #<n>` opts out; anywhere else it does not
body() { printf '%b' "$1" >"$T/prbody"; }
noclose() { held body "$1"; printf '%s' "$out" | grep -c "no line-leading 'Closes"; }
eq "no Closes line is refused" "$(noclose 'Just a change.\n')" 1
eq "Part of #<n> at the start of a line is accepted" "$(noclose 'Summary.\nPart of #29\n')" 0
eq "Part of owner/repo#<n> is accepted" "$(noclose 'Part of acme/widgets#29 (slice 2)\n')" 0
eq "Part of in the middle of a line is refused" "$(noclose 'This is Part of #29.\n')" 1
eq "an indented or quoted Part of is refused" "$(noclose '  Part of #29\n> Part of #29\n')" 1
eq "Part of without an issue number is refused" "$(noclose 'Part of the epic\nPart of #x\n')" 1
eq "Closes in the middle of a line is refused (guard.sh refuses it too: one rule, lib.sh)" "$(noclose 'This closes #29 once merged.\n')" 1
eq "a bulleted Closes is accepted (as guard.sh)" "$(noclose '- Closes #29\n')" 0
eq "No-issue: <reason> is accepted" "$(noclose 'No-issue: an own PR of the user\n')" 0
eq "No-issue: without a reason is refused" "$(noclose 'No-issue: \n')" 1

fx_done merge-pr-git
