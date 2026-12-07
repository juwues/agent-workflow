#!/usr/bin/env bash
# Tests for wt.sh against a local bare origin (no network). Run: bash skills/aw-coordinate/test-wt.sh
set -u
DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
T=$(cd "$T" && pwd -P)
export WF_GLOBAL_SETTINGS="$T/no-global-settings.sh" # never the user's settings file
fail=0; n=0
eq() { n=$((n + 1)); [ "$2" = "$3" ] || { fail=$((fail + 1)); echo "FAIL [$1] want '$3' got '$2'"; }; }
has() { n=$((n + 1)); printf '%s\n' "$out" | grep -qF -- "$2" || { fail=$((fail + 1)); echo "FAIL [$1] no '$2' in: $out"; }; }
q() { git -c user.email=t@t -c user.name=t "$@"; }
wt() { (cd "$1" && shift && bash "$DIR/wt.sh" "$@" 2>&1); }

git init -q --bare "$T/origin.git"
git clone -q "$T/origin.git" "$T/main" 2>/dev/null
cd "$T/main" || exit 1
q checkout -q -b main; echo a >a; q add a; q commit -q -m init; q push -q -u origin main
git remote set-head origin main >/dev/null
git -C "$T/origin.git" symbolic-ref HEAD refs/heads/main # a later clone checks out main whatever init.defaultBranch is
# what the harness does: a worktree on a branch of its own naming, cut from the default branch
agent() { q -C "$T/main" worktree add -q -b "worktree-$1" "$T/wts/$1" main; }

out=$(wt "$T/main" init feat/7-x); rc=$?
eq "main checkout: refused" "$rc" 1
has "main checkout: says why" "is the main checkout"
eq "main checkout: still on main" "$(git -C "$T/main" branch --show-current)" main

out=$(wt "$T/main" nope); eq "usage: exit 64" "$?" 64
out=$(wt "$T/main" init "bad name"); eq "bad branch name: exit 64" "$?" 64
out=$(wt "$T/main" init feat/7-x --dir); eq "--dir without a path: exit 64" "$?" 64
out=$(wt "$T/main" init feat/7-x --dir "$T/nowhere"); eq "--dir missing directory: exit 64" "$?" 64

# a new branch: cut from the fetched default branch, not from the stale local one
git clone -q -b main "$T/origin.git" "$T/other" 2>/dev/null
(cd "$T/other" && echo b >b && q add b && q commit -q -m "main moved" && q push -q origin main)
tip=$(git -C "$T/other" rev-parse HEAD)
agent a1
out=$(wt "$T/wts/a1" init feat/7-x); rc=$?
eq "new branch: exit 0" "$rc" 0
has "new branch: names the source" "branch: feat/7-x (new from origin/main)"
has "new branch: names the worktree" "worktree: $T/wts/a1"
eq "new branch: checked out" "$(git -C "$T/wts/a1" branch --show-current)" feat/7-x
agent a1d
out=$(wt "$T/main" init feat/7-dir --dir "$T/wts/a1d"); eq "--dir from the main checkout: exit 0" "$?" 0
eq "--dir: the branch is in the named worktree" "$(git -C "$T/wts/a1d" branch --show-current)" feat/7-dir
eq "new branch: starts at the fetched default branch" "$(git -C "$T/wts/a1" rev-parse HEAD)" "$tip"
eq "new branch: the harness branch is gone" "$(git -C "$T/main" branch --list worktree-a1)" ""
eq "new branch: no upstream yet (a push sets it)" "$(git -C "$T/wts/a1" rev-parse --abbrev-ref '@{u}' 2>/dev/null)" ""
out=$(wt "$T/wts/a1" init feat/7-x); has "again: nothing to do" "branch: feat/7-x (already here)"

# a dirty worktree is refused
agent a2; echo x >"$T/wts/a2/untracked"
out=$(wt "$T/wts/a2" init feat/8-y); rc=$?
eq "dirty worktree: refused" "$rc" 1
eq "dirty worktree: branch unchanged" "$(git -C "$T/wts/a2" branch --show-current)" worktree-a2
rm "$T/wts/a2/untracked"

# an earlier stage holds the branch: unpushed or uncommitted work keeps it (exit 3, nothing changed)
(cd "$T/wts/a1" && echo c >c && q add c && q commit -q -m work)
out=$(wt "$T/wts/a2" init feat/7-x); rc=$?
eq "other worktree never pushed: exit 3" "$rc" 3
has "never pushed: says so" "was never pushed"
(cd "$T/wts/a1" && q push -q -u origin feat/7-x && echo d >d && q add d && q commit -q -m more)
out=$(wt "$T/wts/a2" init feat/7-x); rc=$?
eq "other worktree with unpushed commits: exit 3" "$rc" 3
has "unpushed commits: says so" "not on origin"
(cd "$T/wts/a1" && q push -q && echo e >dirty)
out=$(wt "$T/wts/a2" init feat/7-x); rc=$?
eq "other worktree dirty: exit 3" "$rc" 3
eq "busy: the other worktree is still there" "$([ -d "$T/wts/a1" ] && echo yes)" yes
eq "busy: this worktree is unchanged" "$(git -C "$T/wts/a2" branch --show-current)" worktree-a2
rm "$T/wts/a1/dirty"

# clean and pushed: taken over, the old worktree removed
head=$(git -C "$T/wts/a1" rev-parse HEAD)
out=$(wt "$T/wts/a2" init feat/7-x); rc=$?
eq "take over: exit 0" "$rc" 0
has "take over: names the old worktree" "taken over from $T/wts/a1"
eq "take over: the old worktree is gone" "$([ -d "$T/wts/a1" ] && echo yes)" ""
eq "take over: same commit" "$(git -C "$T/wts/a2" rev-parse HEAD)" "$head"
eq "take over: on the branch" "$(git -C "$T/wts/a2" branch --show-current)" feat/7-x

# #142: the harness locks an agent's worktree and may keep the lock past the agent. A Claude Code lock goes (clean and
# pushed worktree only); a lock somebody else set, or no reason, stays and the takeover is refused with exit 3.
(cd "$T/other" && q checkout -q -b feat/50-lock && echo l >l50 && q add l50 && q commit -q -m l50 && q push -q origin feat/50-lock)
q -C "$T/main" fetch -q origin
agent l1; (cd "$T/wts/l1" && q switch -q -c feat/50-lock --track origin/feat/50-lock)
q -C "$T/main" worktree lock --reason "claude agent agent-ab12 (pid 4242)" "$T/wts/l1"
agent l2
out=$(wt "$T/wts/l2" init feat/50-lock); rc=$?
eq "claude lock: taken over, exit 0" "$rc" 0
has "claude lock: names the old worktree" "taken over from $T/wts/l1"
eq "claude lock: the old worktree is gone" "$([ -d "$T/wts/l1" ] && echo yes)" ""
eq "claude lock: on the branch" "$(git -C "$T/wts/l2" branch --show-current)" feat/50-lock
q -C "$T/main" worktree remove --force "$T/wts/l2"; q -C "$T/main" branch -D feat/50-lock worktree-l1 worktree-l2 >/dev/null 2>&1
for reason in "mine, keep it" ""; do
  agent l3; (cd "$T/wts/l3" && q switch -q -c feat/50-lock --track origin/feat/50-lock)
  if [ -n "$reason" ]; then q -C "$T/main" worktree lock --reason "$reason" "$T/wts/l3"; else q -C "$T/main" worktree lock "$T/wts/l3"; fi
  agent l4
  out=$(wt "$T/wts/l4" init feat/50-lock); rc=$?
  eq "other lock '$reason': exit 3" "$rc" 3
  has "other lock '$reason': says it is locked" "is locked"
  eq "other lock '$reason': worktree and lock stay" "$([ -d "$T/wts/l3" ] && git -C "$T/main" worktree list --porcelain | grep -c '^locked')" 1
  eq "other lock '$reason': this worktree unchanged" "$(git -C "$T/wts/l4" branch --show-current)" worktree-l4
  q -C "$T/main" worktree unlock "$T/wts/l3"; q -C "$T/main" worktree remove --force "$T/wts/l3"; q -C "$T/main" worktree remove --force "$T/wts/l4"; q -C "$T/main" branch -D feat/50-lock worktree-l3 worktree-l4 >/dev/null 2>&1
done
# a locked worktree with unpushed work: refused before any unlock, the lock stays
agent l5; (cd "$T/wts/l5" && q switch -q -c feat/50-lock --track origin/feat/50-lock && echo u >u5)
q -C "$T/main" worktree lock --reason "claude agent agent-cd34 (pid 1)" "$T/wts/l5"
agent l6
out=$(wt "$T/wts/l6" init feat/50-lock); rc=$?
eq "claude lock, dirty worktree: exit 3, still locked" "$rc:$(git -C "$T/main" worktree list --porcelain | grep -c '^locked')" "3:1"
q -C "$T/main" worktree unlock "$T/wts/l5"; q -C "$T/main" worktree remove --force "$T/wts/l5"; q -C "$T/main" worktree remove --force "$T/wts/l6"; q -C "$T/main" branch -D feat/50-lock worktree-l5 worktree-l6 >/dev/null 2>&1

# the branch only on origin (another machine, or the harness removed the worktree and the local branch went with a sweep)
(cd "$T/other" && q checkout -q -b fix/9-z && echo z >z && q add z && q commit -q -m z && q push -q origin fix/9-z)
agent a3
out=$(wt "$T/wts/a3" init fix/9-z)
has "origin only: from origin" "branch: fix/9-z (from origin/fix/9-z)"
eq "origin only: tracks it" "$(git -C "$T/wts/a3" rev-parse --abbrev-ref '@{u}')" origin/fix/9-z

# a local branch without a worktree, behind origin: switched to and fast-forwarded
q -C "$T/main" worktree remove "$T/wts/a3"
(cd "$T/other" && echo z2 >z2 && q add z2 && q commit -q -m z2 && q push -q origin fix/9-z)
agent a4
out=$(wt "$T/wts/a4" init fix/9-z)
has "local branch: says so" "branch: fix/9-z (local branch)"
eq "local branch: fast-forwarded to origin" "$(git -C "$T/wts/a4" rev-parse HEAD)" "$(git -C "$T/other" rev-parse fix/9-z)"

# the main checkout holding the branch is never removed
q -C "$T/main" checkout -q -b docs/5-m
agent a5
out=$(wt "$T/wts/a5" init docs/5-m); rc=$?
eq "branch in the main checkout: refused" "$rc" 1
eq "branch in the main checkout: it is still there" "$(git -C "$T/main" branch --show-current)" docs/5-m

# no setup hook in the project: no setup line (every case above)
has_not() { n=$((n + 1)); ! printf '%s\n' "$out" | grep -qF -- "$2" || { fail=$((fail + 1)); echo "FAIL [$1] '$2' in: $out"; }; }
has_not "no setup hook: no setup line" "setup:"

# #132: the project's one-time setup (the harness installs nothing): wf_install as the fallback, once per worktree
q -C "$T/main" checkout -q main
(cd "$T/other" && q checkout -q main && q pull -q origin main && q checkout -q -b feat/31-setup && mkdir -p .claude &&
  printf 'deps/\n' >.gitignore &&
  printf '%s\n' 'wf_install() { echo install >>"$T/setup.log"; mkdir -p deps; echo 1 >deps/ok; }' >.claude/issue-workflow.sh &&
  q add -A && q commit -q -m cfg && q push -q origin feat/31-setup)
agent a6
out=$(T=$T wt "$T/wts/a6" init feat/31-setup); rc=$?
eq "setup: exit 0" "$rc" 0
has "setup: ran, after the branch line" "setup: wf_install (ran)"
eq "setup: the hook ran in the worktree, once" "$([ -f "$T/wts/a6/deps/ok" ] && echo yes):$(grep -c . "$T/setup.log")" "yes:1"
eq "setup: marker in the worktree's git dir" "$(cut -d' ' -f1 "$(git -C "$T/wts/a6" rev-parse --absolute-git-dir)/wf-setup")" wf_install
out=$(T=$T wt "$T/wts/a6" init feat/31-setup); rc=$?
has "setup rerun (branch already here): already done" "setup: wf_install (already done)"
eq "setup rerun: the hook did not run again" "$rc:$(grep -c . "$T/setup.log")" "0:1"
# a failing setup (wf_setup wins over wf_install): its last line, exit 0, no marker
(cd "$T/other" && q checkout -q -b feat/32-fail &&
  printf '%s\n' 'wf_setup() { echo "creating venv"; echo "venv: no python 3.10" >&2; return 1; }' >>.claude/issue-workflow.sh &&
  q add -A && q commit -q -m fail && q push -q origin feat/32-fail)
agent a7
out=$(T=$T wt "$T/wts/a7" init feat/32-fail); rc=$?
eq "setup fails: exit 0, branch in place" "$rc:$(git -C "$T/wts/a7" branch --show-current)" "0:feat/32-fail"
has "setup fails: names the hook and its last line" "setup: wf_setup (failed: venv: no python 3.10)"
eq "setup fails: no marker" "$([ -f "$(git -C "$T/wts/a7" rev-parse --absolute-git-dir)/wf-setup" ] && echo yes || echo no)" no

# review round 2: a setup that rewrites a tracked file (npm install and its lockfile) leaves the worktree clean, so the
# next stage can take the branch over; the worker's own changes on a rerun stay
(cd "$T/other" && q checkout -q -b feat/33-lock && echo l >lock.txt &&
  printf '%s\n' 'wf_setup() { echo rewritten >>lock.txt; mkdir -p deps; }' >>.claude/issue-workflow.sh &&
  q add -A && q commit -q -m lock && q push -q origin feat/33-lock)
agent a8
out=$(T=$T wt "$T/wts/a8" init feat/33-lock); rc=$?
has "setup rewrote a tracked file: restored and said so" "setup: restored lock.txt (the setup changed it; the worktree stays clean for the next stage)"
eq "setup rewrote a tracked file: worktree clean, exit 0" "$rc:$(git -C "$T/wts/a8" status --porcelain | wc -l | tr -d ' ')" "0:0"
rm -f "$(git -C "$T/wts/a8" rev-parse --absolute-git-dir)/wf-setup"; echo mine >>"$T/wts/a8/z8"; (cd "$T/wts/a8" && git add z8)
out=$(T=$T wt "$T/wts/a8" init feat/33-lock)
eq "rerun with the worker's own change: it stays, the setup's change is restored" "$(git -C "$T/wts/a8" status --porcelain | tr '\n' ' ')" "A  z8 "
agent a9
out=$(T=$T wt "$T/wts/a9" init feat/33-lock); rc=$?
eq "next stage takes over: refused while the worker's change is there (exit 3)" "$rc" 3

echo "wt: $((n - fail))/$n passed"
[ $fail = 0 ]
