#!/usr/bin/env bash
# Integration tests for merge-pr.sh prep's CI skip (#94): a base change that touched none of the PR's files is merged and
# verified locally, nothing is pushed, and the pushed head's CI decides. Local bare origin, gh stubbed.
# Run: bash bin/test-merge-pr-skip.sh
set -u
DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=testkit.sh
. "$DIR/testkit.sh" # $T, isolation, pinned git (main, no background gc), gh/ssh stubs, eq
unset WF_PREP_SKIP_DISJOINT
q() { git -c user.email=t@t -c user.name=t "$@"; }

# Repo: bare origin, main checkout $R/main, PR worktree $R/wt on feat/7-x (PR 7 closes #70); CHANGELOG.md is union-merged.
R="$T/r"; mkdir -p "$R"; git init -q --bare "$R/origin.git"; git clone -q "$R/origin.git" "$R/main" 2>/dev/null
cd "$R/main" || exit 1
q checkout -q -b main; mkdir .claude
cat >.claude/issue-workflow.sh <<'EOF'
wf_verify() { [ ! -f "$T/FAILVERIFY" ] || { echo verify-failed; return 1; }; echo "verify-ok $(git rev-parse HEAD) $(ls | tr '\n' ' ')"; }
wf_prep_check() { echo "prep-check on $(git rev-parse HEAD)"; }
EOF
echo 'CHANGELOG.md merge=union' >.gitattributes
printf '# Changelog\n\n## [Unreleased]\n\n- old line\n' >CHANGELOG.md
echo a >a; echo s >shared; q add -A; q commit -qm init; q push -q origin main 2>/dev/null
q worktree add -q -b feat/7-x "$R/wt" 2>/dev/null
pr_commit() { (cd "$R/wt" && "$@" && q add -A && q commit -qm pr && q push -q -u origin feat/7-x 2>/dev/null); }
pr_commit eval 'echo b >b; printf "# Changelog\n\n## [Unreleased]\n\n- pr line\n- old line\n" >CHANGELOG.md'
main_commit() { (cd "$R/main" && "$@" && q add -A && q commit -qm base && q push -q origin main 2>/dev/null); }

fx_gh_stub <<'EOF' # PR-specific arms; repo view, actions/runs and the unhandled-call failure are testkit's
  "pr view 7 --json state,headRefName,baseRefName,labels,body")
    jq -nc '{state: "OPEN", headRefName: "feat/7-x", baseRefName: "main", labels: [], body: "Closes #70\n## Review\nroute: lead · by: opus\nlows: 0\n"}' ;;
  "pr checks 7 --json name,workflow") [ -f "$T/checks" ] || { echo "no checks reported on the 'x' branch" >&2; exit 1; }
    jq -c '[.[] | {name, workflow: ""}]' "$T/checks" ;;
  "pr checks 7 --json name,bucket") [ -f "$T/checks" ] || { echo "no checks reported on the 'x' branch" >&2; exit 1; }; cat "$T/checks" ;;
  "pr view 7 --json files"*) printf 'b\t1\t0\n' ;;
  "pr diff 7 --name-only") git -C "$R/origin.git" diff --name-only main...feat/7-x ;;
  "pr view 7 --json headRefOid"*) git -C "$R/origin.git" rev-parse refs/heads/feat/7-x ;;
  "issue view 70 --json labels"*) : ;;
EOF
export R MERGE_PR_HEAD_POLLS=2 MERGE_PR_POLL_SECS=0 MERGE_PR_CI_WAIT=0
gd=$(git -C "$R/wt" rev-parse --absolute-git-dir)
prep() { out=$(cd "$R/main" && bash "$DIR/merge-pr.sh" prep 7 2>&1); rc=$?; [ -z "${DBG:-}" ] || printf "%s\n--\n" "$out" >&2; }
remote() { git -C "$R/origin.git" rev-parse refs/heads/feat/7-x; }
has() { printf '%s\n' "$out" | grep -c -- "$1"; }
pass='[{"name":"test","bucket":"pass"}]'

# 1. disjoint base change (a new file): merged and verified locally, nothing pushed
main_commit eval 'echo c >c'
printf '%s' "$pass" >"$T/checks"; head0=$(remote); prep
eq "skip: ready on the pushed head's passing CI" "$rc:$(has '^ready: gh pr merge 7 --merge$')" "0:1"
eq "skip: the reason is printed" "$(has "^skip CI round: origin/main touched none of the PR's files (1 base file(s)): merged tree verified locally, not pushed; GitHub merges head ${head0:0:7}, whose CI decides$")" 1
eq "skip: verify ran on the merged tree (base file c present)" "$(printf '%s\n' "$out" | grep '^verify-ok' | grep -c ' c ')" 1
eq "skip: wf_prep_check ran on the merged tree, not the reset head" "$(has '^prep-check on ')$(printf '%s\n' "$out" | grep -c "^prep-check on $head0")" "10"
eq "skip: nothing pushed, worktree back on the pushed head" "$(remote):$(git -C "$R/wt" rev-parse HEAD)" "$head0:$head0"
eq "skip: worktree clean, no expectation records" "$(git -C "$R/wt" status --porcelain | wc -l | tr -d ' '):$(ls "$gd"/prep-expect* 2>/dev/null | wc -l | tr -d ' ')" "0:0"
eq "skip: record names head, base, merged tree" "$(cut -d' ' -f1,2 "$gd/prep-skip")" "$head0 $(git -C "$R/origin.git" rev-parse main)"
eq "skip: the reset-away merged head is not recorded as verified (prep-verified)" "$([ -f "$gd/prep-verified" ] && echo yes || echo no)" no

# 2. a rerun (after a WAIT) on the same head and base: merges again, does not verify again
prep
eq "skip rerun: verified before, no verify, ready" "$rc:$(has '^verified before by prep'):$(has '^verify-ok'):$(has '^ready:')" "0:1:0:1"
# #236: a repo prep cannot name (its origin is no GitHub remote) gets the plain merge from any session, as guard.sh lets it through
out=$(cd "$R/main" && CLAUDE_PROJECT_DIR=$T bash "$DIR/merge-pr.sh" prep 7 2>&1); rc=$?
eq "ready line, repo unknown, session elsewhere: the plain merge" "$rc:$(has '^ready: gh pr merge 7 --merge$')" "0:1"
# the pushed head's CI decides: failed = NOT READY, pending = WAIT
printf '[{"name":"test","bucket":"fail"}]' >"$T/checks"; prep
eq "skip: a failed check of the pushed head is NOT READY" "$rc:$(has '^CI: failed check(s): test')" "1:1"
printf '[{"name":"test","bucket":"pending"}]' >"$T/checks"; prep
eq "skip: a pending check of the pushed head is a WAIT" "$rc:$(has '^WAIT #7: CI pending: test')" "2:1"
printf '%s' "$pass" >"$T/checks"
# a stale or broken record verifies again
echo "garbage" >"$gd/prep-skip"; prep
eq "skip: a broken record verifies again" "$rc:$(has '^verify-ok'):$(has '^skip CI round')" "0:1:1"

# 3. a failed verify on a skip candidate: NOT READY, worktree reset, nothing pushed, no record
main_commit eval 'echo d >d'; touch "$T/FAILVERIFY"; prep; rm "$T/FAILVERIFY"
eq "skip candidate, verify fails: exit 64, nothing pushed, worktree reset" "$rc:$(has 'verify failed on the head'):$(remote):$(git -C "$R/wt" rev-parse HEAD)" "64:1:$head0:$head0"
eq "... no record for this base" "$(cut -d' ' -f2 "$gd/prep-skip")" "$(git -C "$R/origin.git" rev-parse main~1)"
prep; eq "... the rerun verifies and skips" "$rc:$(has '^verify-ok'):$(has '^skip CI round')" "0:1:1"

# 3b. the other NOT READY exits of a skip candidate reset too: a verify that changes a tracked file, an install that does
main_commit eval 'echo d2 >d2'
cp "$R/main/.claude/issue-workflow.sh" "$T/cfg"
echo 'wf_verify() { echo x >>b; echo verify-rewrote; }' >>"$R/main/.claude/issue-workflow.sh"
prep
eq "skip candidate, verify changes a tracked file: NOT READY, worktree back on the pushed head, nothing pushed" "$rc:$(has '^verify or build changed tracked files'):$(git -C "$R/wt" rev-parse HEAD):$(remote)" "1:1:$head0:$head0"
git -C "$R/wt" checkout -q -- b; cp "$T/cfg" "$R/main/.claude/issue-workflow.sh"
echo 'wf_install() { echo x >>b; }' >>"$R/main/.claude/issue-workflow.sh"
main_commit eval 'echo "{}" >package.json'
prep
eq "skip candidate, install changes a tracked file: NOT READY, worktree back on the pushed head, nothing pushed" "$rc:$(has '^wf_install changed tracked files'):$(git -C "$R/wt" rev-parse HEAD):$(remote)" "1:1:$head0:$head0"
git -C "$R/wt" checkout -q -- b; cp "$T/cfg" "$R/main/.claude/issue-workflow.sh"
prep; eq "... the rerun skips" "$rc:$(has '^skip CI round')" "0:1"

# 4. overlap: the base changes a file the PR changes too: today's full round (push), with the reason
pr_commit eval 'echo pr >>shared'; head1=$(remote)
main_commit eval 'echo base >shared.new; mv shared.new shared; echo s >>shared'
prep
eq "overlap: no skip, reason names the file" "$(has "^no CI skip: base and PR both touch shared$")" 1
eq "overlap: the merged head is pushed" "$(git -C "$R/origin.git" merge-base --is-ancestor main feat/7-x && echo merged)" "merged"
printf '%s' "$pass" >"$T/checks"; prep; eq "overlap: rerun is ready" "$rc:$(has '^ready:')" "0:1"

# 5. rename overlap: the PR renames a file the base changes
pr_commit eval 'git mv a a2'
main_commit eval 'echo a-base >>a'
prep
eq "rename: the old path counts as touched" "$(has '^no CI skip: base and PR both touch a$')" 1
prep >/dev/null

# 6. a base change under .github/ never skips
main_commit eval 'mkdir -p .github && echo x >.github/x.yml'
prep
eq ".github: no skip" "$(has '^no CI skip: the base changes .github/x.yml under .github/$'):$(git -C "$R/origin.git" merge-base --is-ancestor main feat/7-x && echo pushed)" "1:pushed"
prep >/dev/null

# 7. unpushed commits on the head: no skip (the push runs CI anyway)
main_commit eval 'echo e >e'
(cd "$R/wt" && echo l >l && q add l && q commit -qm local)
prep
eq "unpushed: no skip, pushed" "$(has '^no CI skip: unpushed commits on the head$'):$(git -C "$R/origin.git" merge-base --is-ancestor main feat/7-x && echo pushed)" "1:pushed"
prep >/dev/null

# 8. WF_PREP_SKIP_DISJOINT=0: no skip
main_commit eval 'echo f >f'
echo 'WF_PREP_SKIP_DISJOINT=0' >>"$R/main/.claude/issue-workflow.sh"
prep
eq "WF_PREP_SKIP_DISJOINT=0: no skip, pushed" "$(has '^no CI skip: WF_PREP_SKIP_DISJOINT=0$'):$(git -C "$R/origin.git" merge-base --is-ancestor main feat/7-x && echo pushed)" "1:pushed"
sed -i.bak '$d' "$R/main/.claude/issue-workflow.sh"; rm -f "$R/main/.claude/issue-workflow.sh.bak"
prep >/dev/null

# 9. a reset that cannot keep a local change (an install rewrote an allowed lockfile the base changed): the push path
echo 'wf_install() { echo rewritten >>package-lock.json; }' >>"$R/main/.claude/issue-workflow.sh"
# the worktree was set up before (#132: once per worktree), so this case is the install after a base change only
(cd "$R/main" && . "$DIR/lib.sh" && wf_load && wf_setup_worktree "$R/wt" >/dev/null); rm -f "$R/wt/package-lock.json"
main_commit eval 'echo l1 >package-lock.json; echo g >g'
prep
eq "reset fails: falls back to the push" "$(has '^no CI skip: reset to .* failed'):$(git -C "$R/origin.git" merge-base --is-ancestor main feat/7-x && echo pushed)" "1:pushed"
sed -i.bak '$d' "$R/main/.claude/issue-workflow.sh"; rm -f "$R/main/.claude/issue-workflow.sh.bak"

prep >/dev/null

# 10. a merge=union path both sides touch (#157): GitHub merges without the driver, so the PR would conflict there; no
# skip, the union-merged head is pushed and carries both lines
main_commit eval 'printf "# Changelog\n\n## [Unreleased]\n\n- base line\n- old line\n" >CHANGELOG.md'
prep
eq "union overlap: no skip, reason names the union path" "$(has '^no CI skip: base and PR both touch CHANGELOG.md (merge=union: GitHub merges without it)$'):$(has '^skip CI round')" "1:0"
eq "union overlap: the merged head is pushed" "$(git -C "$R/origin.git" merge-base --is-ancestor main feat/7-x && echo pushed)" "pushed"
cl=$(git -C "$R/origin.git" show feat/7-x:CHANGELOG.md)
eq "union overlap: the pushed CHANGELOG keeps both lines, no conflict markers" "$(grep -c -e '^- pr line$' -e '^- base line$' <<<"$cl"):$(grep -c '^<<<<<<<' <<<"$cl")" "2:0"
printf '%s' "$pass" >"$T/checks"; prep; eq "union overlap: rerun is ready" "$rc:$(has '^ready:')" "0:1"

# 11. a union path and an ordinary path both touched (an identical new file on both sides merges cleanly): both named
# (case 9 leaves an allowed local lockfile in the worktree: committed by name, not add -A)
(cd "$R/wt" && echo same >m && printf "# Changelog\n\n## [Unreleased]\n\n- pr line 2\n- base line\n- pr line\n- old line\n" >CHANGELOG.md && q add m CHANGELOG.md && q commit -qm pr && q push -q origin feat/7-x 2>/dev/null)
main_commit eval 'echo same >m; printf "# Changelog\n\n## [Unreleased]\n\n- base line 2\n- base line\n- old line\n" >CHANGELOG.md'
prep
eq "mixed overlap: no skip, both named" "$(has '^no CI skip: base and PR both touch m, CHANGELOG.md (merge=union: GitHub merges without it)$'):$(git -C "$R/origin.git" merge-base --is-ancestor main feat/7-x && echo pushed)" "1:pushed"

fx_done merge-pr-skip
