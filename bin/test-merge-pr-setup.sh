#!/usr/bin/env bash
# Integration tests for merge-pr.sh prep's one-time worktree setup (#132), the verify record with WF_REGEN_GLOBS (#133)
# and after's own main-checkout update without wf_after_merge (#134). Local bare origin, gh and orca stubbed.
# Run: bash bin/test-merge-pr-setup.sh
set -u
DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=testkit.sh
. "$DIR/testkit.sh" # $T, isolation, pinned git (main, no background gc), gh/ssh stubs, eq
q() { git -c user.email=t@t -c user.name=t "$@"; }
printf '#!/usr/bin/env bash\nexit 1\n' >"$T/bin/orca"; chmod +x "$T/bin/orca" # no Orca: the sweep keeps what it cannot prove

# Repo: bare origin, main checkout $R/main, PR worktree $R/wt on feat/7-x. The config is untracked and ignored
# (info/exclude), so the main checkout stays clean for after's fast-forward; deps/ is what a setup installs.
R="$T/r"; mkdir -p "$R"; git init -q --bare "$R/origin.git"; git clone -q "$R/origin.git" "$R/main" 2>/dev/null
cd "$R/main" || exit 1
q checkout -q -b main; mkdir .claude; printf '.claude/\ndeps/\n' >>.git/info/exclude
CFG="$R/main/.claude/issue-workflow.sh"
base_cfg() { cat >"$CFG" <<'EOF'
WF_PREP_SKIP_DISJOINT=0
wf_verify() {
  [ ! -f "$T/needdeps" ] || [ -f deps/ok ] || { echo "verify-failed: no deps"; return 1; }
  [ ! -f "$T/samebytes" ] || { rm -rf dist; mkdir dist; cp "$T/dist-x" dist/x.js; }
  [ ! -f "$T/otherbytes" ] || echo changed >>dist/x.js
  if [ -f "$T/restore" ]; then c=$(cat a); echo x >>a; git status -s >/dev/null; printf '%s\n' "$c" >a; git status -s >/dev/null; fi
  echo verify-ok
}
EOF
}
base_cfg
echo a >a; echo l >lock.txt; mkdir dist; echo 'bundle 1' >dist/x.js; cp dist/x.js "$T/dist-x"
q add -A; q commit -qm init; q push -q origin main 2>/dev/null
q worktree add -q -b feat/7-x "$R/wt" 2>/dev/null
k=0
pr_commit() { k=$((k + 1)); (cd "$R/wt" && echo "$k" >"pr$k" && q add -A && q commit -qm "pr $k" && q push -q -u origin feat/7-x 2>/dev/null); }
main_commit() { k=$((k + 1)); (cd "$R/main" && echo "$k" >"base$k" && q add -A && q commit -qm "base $k" && q push -q origin main 2>/dev/null); }
pr_commit; main_commit

fx_gh_stub <<'EOF' # PR-specific arms; repo view, actions/runs and the unhandled-call failure are testkit's
  "pr view 7 --json state,headRefName,baseRefName,labels,body")
    jq -nc '{state: "OPEN", headRefName: "feat/7-x", baseRefName: "main", labels: [], body: "No-issue: test\n## Review\nroute: lead · by: opus\nlows: 0\n"}' ;;
  "pr checks 7 --json name,workflow") jq -nc '[{name: "test", workflow: ""}]' ;;
  "pr checks 7 --json name,bucket") echo '[{"name":"test","bucket":"pass"}]' ;;
  "pr view 7 --json files"*) printf 'b\t1\t0\n' ;;
  "pr diff 7 --name-only") git -C "$R/origin.git" diff --name-only main...feat/7-x ;;
  "pr view 7 --json headRefOid"*) git -C "$R/origin.git" rev-parse refs/heads/feat/7-x ;;
  "pr view 7 --json state,headRefOid,baseRefName") printf '{"state":"MERGED","headRefOid":"abc","baseRefName":"main"}' ;;
  "pr view 7 --json body"*) printf 'No-issue: test\n' ;;
EOF
export R MERGE_PR_HEAD_POLLS=2 MERGE_PR_POLL_SECS=0 MERGE_PR_CI_WAIT=0
gd=$(git -C "$R/wt" rev-parse --absolute-git-dir)
prep() { out=$(cd "$R/main" && bash "$DIR/merge-pr.sh" prep 7 2>&1); rc=$?; [ -z "${DBG:-}" ] || printf "%s\n--\n" "$out" >&2; }
remote() { git -C "$R/origin.git" rev-parse refs/heads/feat/7-x; }
has() { printf '%s\n' "$out" | grep -c -- "$1"; }
setups() { [ -f "$T/setup.log" ] && grep -c . "$T/setup.log" || echo 0; }

# --- #132: one-time worktree setup ---
# no setup hook: prep as before, no setup line, no marker
prep
eq "no hook: ready, no setup line, no marker" "$rc:$(has '^setup:'):$([ -f "$gd/wf-setup" ] && echo yes || echo no)" "0:0:no"

# a project with wf_install only and a fresh worktree (verify needs deps/): the first prep installs once, before verify
touch "$T/needdeps"
echo 'wf_install() { echo install >>"$T/setup.log"; mkdir -p deps; echo 1 >deps/ok; }' >>"$CFG"
pr_commit; main_commit; prep
eq "wf_install as setup: runs once, then verify passes" "$rc:$(has "^setup: wf_install in $R/wt$"):$(setups):$(has '^verify-ok'):$(has '^ready:')" "0:1:1:1:1"
eq "wf_install as setup: runs before the base merge (setup line before the merge line)" "$(printf '%s\n' "$out" | grep -n '^setup:\|^behind' | cut -d: -f2 | awk '{print $1}' | tr '\n' ' ')" "setup behind "
eq "setup marker in the worktree's own git dir, not the main checkout's" "$(cut -d' ' -f1 "$gd/wf-setup"):$([ -f "$R/main/.git/wf-setup" ] && echo main || echo none)" "wf_install:none"
pr_commit; main_commit; prep
eq "second prep in the same worktree: no setup again" "$rc:$(has '^setup:'):$(setups)" "0:0:1"

# a fresh worktree again (the dependencies are gone and so is the marker): set up again
rm -rf "$R/wt/deps" "$gd/wf-setup"; pr_commit; prep
eq "marker gone: set up again" "$rc:$(has '^setup: wf_install'):$(setups)" "0:1:2"
# a corrupt marker counts as none
echo garbage >"$gd/wf-setup"; pr_commit; prep
eq "corrupt marker: set up again" "$rc:$(setups)" "0:3"

# wf_setup wins over wf_install; a failure: exit 64, nothing merged or pushed, the marker stays the old one
echo 'wf_setup() { echo setup >>"$T/setup.log"; [ ! -f "$T/setupfail" ] || { echo "venv: no python"; return 1; }; mkdir -p deps; echo 1 >deps/ok; }' >>"$CFG"
touch "$T/setupfail"; pr_commit; main_commit; head0=$(git -C "$R/wt" rev-parse HEAD); prep
eq "wf_setup fails: exit 64 with its name, nothing merged or pushed" "$rc:$(has "worktree setup (wf_setup) failed in $R/wt (nothing merged or pushed)"):$(git -C "$R/wt" rev-parse HEAD):$(remote):$(has '^verify-ok')" "64:1:$head0:$head0:0"
eq "wf_setup fails: marker not rewritten" "$(cut -d' ' -f1 "$gd/wf-setup")" "wf_install"
rm -f "$T/setupfail"; prep
eq "the rerun after the failure runs wf_setup again and is ready" "$rc:$(has '^setup: wf_setup'):$(has '^ready:'):$(cut -d' ' -f1 "$gd/wf-setup")" "0:1:1:wf_setup"

# a changed hook definition runs once more; a setup that changes a tracked file: NOT READY, nothing merged or pushed
echo 'wf_setup() { echo setup2 >>"$T/setup.log"; echo rewritten >>lock.txt; }' >>"$CFG"
pr_commit; main_commit; head0=$(git -C "$R/wt" rev-parse HEAD); prep
eq "setup changed a tracked file: NOT READY before the merge" "$rc:$(has "^wf_setup changed tracked files in $R/wt: lock.txt: commit them"):$(git -C "$R/wt" rev-parse HEAD):$(remote)" "1:1:$head0:$head0"
git -C "$R/wt" checkout -q -- lock.txt
echo 'WF_DIRTY_OK_GLOBS=(lock.txt)' >>"$CFG"; echo 'wf_setup() { echo setup3 >>"$T/setup.log"; echo rewritten >>lock.txt; }' >>"$CFG"
prep
eq "... inside WF_DIRTY_OK_GLOBS: passes" "$rc:$(has '^setup: wf_setup'):$(has '^ready:')" "0:1:1"
git -C "$R/wt" checkout -q -- lock.txt
# review round 1: the setup rewrote an allowed file the base also changes: restored before the merge (git would refuse to
# start it), a file the setup did not change and one the base leaves alone stay as they are
echo 'wf_setup() { echo setup4 >>"$T/setup.log"; echo rewritten >>lock.txt; echo own >>a.lock; }' >>"$CFG"
echo 'WF_DIRTY_OK_GLOBS=(lock.txt a.lock)' >>"$CFG"
(cd "$R/wt" && echo x >a.lock && q add a.lock && q commit -qm alock && q push -q 2>/dev/null)
(cd "$R/main" && git pull -q --ff-only origin main 2>/dev/null; echo "base lock" >lock.txt && q commit -qam "base lock" && q push -q origin main 2>/dev/null)
prep
eq "setup rewrote an allowed file the base changes: restored, merged, ready" "$rc:$(has '^setup: wf_setup'):$(has '^restored lock.txt before the merge (allowed local change; the base changes it)'):$(has '^ready:'):$(git -C "$R/wt" show HEAD:lock.txt)" "0:1:1:1:base lock"
eq "... the setup's change to a file the base leaves alone stays" "$(git -C "$R/wt" diff --name-only HEAD | tr '\n' ' ')" "a.lock "
git -C "$R/wt" checkout -q -- a.lock lock.txt
# review round 2: the same when an earlier setup (wt.sh init, a hand-run install) left the allowed file dirty and prep
# runs no setup itself (marker current)
echo rewritten-before >>"$R/wt/lock.txt"
(cd "$R/main" && git pull -q --ff-only origin main 2>/dev/null; echo "base lock 2" >lock.txt && q commit -qam "base lock 2" && q push -q origin main 2>/dev/null)
prep
eq "allowed file dirty from an earlier setup, base changes it: restored, merged, ready" "$rc:$(has '^setup: wf_setup in'):$(has '^restored lock.txt before the merge (allowed local change; the base changes it)'):$(has '^ready:'):$(git -C "$R/wt" show HEAD:lock.txt)" "0:0:1:1:base lock 2"
git -C "$R/wt" checkout -q -- a.lock lock.txt 2>/dev/null

# lib.sh directly: twice in a row is a no-op; no hook writes no marker
lib() { (cd "$1" && . "$DIR/lib.sh" && wf_load && eval "$2" && wf_setup_worktree "$1"; echo "rc=$?"); }
eq "lib: a second call in a row does nothing (2)" "$(lib "$R/wt" ':' | tail -1)" "rc=2"
git -C "$R/main" worktree add -q -b feat/8-y "$R/wt2" 2>/dev/null
eq "lib: no hook: 2, no marker" "$(lib "$R/wt2" 'unset -f wf_setup wf_install' | tail -1):$([ -f "$(git -C "$R/wt2" rev-parse --absolute-git-dir)/wf-setup" ] && echo yes || echo no)" "rc=2:no"
git -C "$R/main" worktree remove -f "$R/wt2"; git -C "$R/main" branch -q -D feat/8-y
base_cfg; rm -f "$T/needdeps"

# --- #133: WF_REGEN_GLOBS files rewritten with the same bytes do not cost the verify record ---
touch "$T/samebytes"; pr_commit; main_commit; prep
eq "no WF_REGEN_GLOBS: a same-bytes rebuild is not recorded (as before)" "$rc:$(has 'touched tracked files in .*this verify is not recorded')" "0:1"
printf '%s\n' "WF_REGEN_GLOBS=('dist/**')" 'wf_regen() { :; }' >>"$CFG"
pr_commit; main_commit; prep
eq "WF_REGEN_GLOBS: a same-bytes rebuild is recorded" "$rc:$(has 'not recorded'):$(cut -d' ' -f1 "$gd/prep-verified")" "0:0:$(git -C "$R/wt" rev-parse HEAD)"
prep
eq "... the rerun on the same head is verified before" "$rc:$(has '^verified before by prep'):$(has '^verify-ok')" "0:1:0"
touch "$T/restore"; pr_commit; prep; rm -f "$T/restore"
eq "a glob file and a file outside the globs touched: not recorded" "$rc:$(has 'touched tracked files in .*this verify is not recorded')" "0:1"
rm -f "$T/samebytes"; touch "$T/otherbytes"; pr_commit; head0=$(git -C "$R/wt" rev-parse HEAD); prep
eq "other bytes under the globs: NOT READY with the wf_regen hint, nothing pushed" "$rc:$(has "^verify or build changed generated files (WF_REGEN_GLOBS) in $R/wt: dist/x.js: the committed output is stale; run wf_regen there"):$(remote)" "1:1:$head0"
git -C "$R/wt" checkout -q -- dist/x.js
printf '%s\n' 'unset -f wf_regen' >>"$CFG"; prep
eq "... without wf_regen: the plain message" "$rc:$(has '^verify or build changed tracked files in')" "1:1"
git -C "$R/wt" checkout -q -- dist/x.js; rm -f "$T/otherbytes"
# the CI skip's record (prep-skip) too: a disjoint base change, same-bytes rebuild, rerun verified before
base_cfg; printf '%s\n' "WF_REGEN_GLOBS=('dist/**')" 'WF_PREP_SKIP_DISJOINT=1' >>"$CFG"; touch "$T/samebytes"
main_commit; prep
eq "skip path: same-bytes rebuild under the globs is recorded" "$rc:$(has '^skip CI round'):$(has 'not recorded')" "0:1:0"
prep
eq "... the skip rerun is verified before" "$rc:$(has '^verified before by prep'):$(has '^verify-ok')" "0:1:0"
rm -f "$T/samebytes"; base_cfg

# --- #134: after updates the main checkout itself when the project has no wf_after_merge ---
after() { out=$(cd "$R/main" && bash "$DIR/merge-pr.sh" after 7 "done" 2>&1); rc=$?; [ -z "${DBG:-}" ] || printf "%s\n--\n" "$out" >&2; }
git clone -q "$R/origin.git" "$R/other" 2>/dev/null
other_commit() { (cd "$R/other" && git pull -q --ff-only origin main && echo o >>o && q add -A && q commit -qm other && q push -q origin main 2>/dev/null); }
other_commit; after
eq "no hook: main checkout fast-forwarded" "$(has "^main checkout: updated to $(git -C "$R/main" rev-parse --short HEAD)$"):$(git -C "$R/main" rev-parse HEAD)" "1:$(git -C "$R/origin.git" rev-parse main)"
after
eq "no hook, nothing new: up to date" "$(has '^main checkout: up to date$')" 1
other_commit; git -C "$R/main" checkout -q -b side; after
eq "main checkout on another branch: not updated, exit 1" "$rc:$(has '^main checkout: not updated: on side, not main$')" "1:1"
git -C "$R/main" checkout -q main; echo local >"$R/main/l"; (cd "$R/main" && q add l && q commit -qm local); localc=$(git -C "$R/main" rev-parse HEAD); after
eq "local commit on main: not updated, exit 1, the commit stays" "$rc:$(has '^main checkout: not updated: '):$(git -C "$R/main" rev-parse HEAD)" "1:1:$localc"
git -C "$R/main" reset -q --hard origin/main~1 2>/dev/null; git -C "$R/main" reset -q --hard "$(git -C "$R/origin.git" rev-parse main~1)"
git -C "$R/main" remote set-url origin "$T/nope.git"; after; git -C "$R/main" remote set-url origin "$R/origin.git"
eq "fetch fails: not updated, exit 1" "$rc:$(has '^main checkout: not updated: git fetch origin main failed$')" "1:1"
echo 'wf_after_merge() { echo "hook ran"; }' >>"$CFG"; after
eq "with wf_after_merge: the hook runs, no built-in update" "$(has '^hook ran$'):$(has '^main checkout:'):$(git -C "$R/main" rev-parse HEAD)" "1:0:$(git -C "$R/origin.git" rev-parse main~1)"

fx_done merge-pr-setup
