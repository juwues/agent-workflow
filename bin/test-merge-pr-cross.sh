#!/usr/bin/env bash
# Integration tests for merge-pr.sh prep/after on a PR of another repo (-R / -C, agent-workflow#44), the dependency install after a
# large base merge (#93) and a CHANGELOG line a base merge moved under a released version (#92). Local bare origins
# under a `github.com/<owner>/<repo>.git` path (so their origin names a GitHub repo), gh stubbed.
# Run: bash bin/test-merge-pr-cross.sh
set -u
DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=testkit.sh
. "$DIR/testkit.sh" # $T, isolation, pinned git (main, no background gc), gh/ssh stubs, eq
q() { git -c user.email=t@t -c user.name=t "$@"; }

# Repo A (acme/widgets): the coordinator's checkout, whose own config must not run for B's PR.
mkdir -p "$T/github.com/acme"
git init -q --bare "$T/github.com/acme/widgets.git"; git clone -q "$T/github.com/acme/widgets.git" "$T/A" 2>/dev/null
mkdir "$T/A/.claude"; echo 'wf_verify() { echo verify-A; }; wf_after_merge() { echo after-A; }' >"$T/A/.claude/issue-workflow.sh"
(cd "$T/A" && q checkout -q -b main && q add -A && q commit -qm a && q push -q origin main 2>/dev/null)

# Repo B (acme/tools): main checkout $T/B, PR worktree $T/Bwt on feat/5-x (PR 5 closes #50).
git init -q --bare "$T/github.com/acme/tools.git"; git clone -q "$T/github.com/acme/tools.git" "$T/B" 2>/dev/null
cd "$T/B" || exit 1
q checkout -q -b main; mkdir .claude
cat >.claude/issue-workflow.sh <<'EOF'
wf_verify() { echo "verify-B in $(basename "$PWD")"; }
wf_install() { echo install-B >>"$T/install.log"; }
wf_after_merge() { echo "after-B in $(basename "$PWD") on $(git branch --show-current) keep=$WF_KEEP_CWD"; }
WF_PREP_SKIP_DISJOINT=0 # these cases expect the push path; the CI skip (#94) has its own suite, test-merge-pr-skip.sh
EOF
printf '# Changelog\n\n## [Unreleased]\n\n### Fixed\n\n- old line\n' >CHANGELOG.md
echo '{}' >package.json; echo a >a; q add -A; q commit -qm init; q push -q origin main 2>/dev/null
q worktree add -q -b feat/5-x "$T/Bwt" 2>/dev/null
(cd "$T/Bwt" && echo b >b && printf '# Changelog\n\n## [Unreleased]\n\n### Fixed\n\n- old line\n- pr line\n' >CHANGELOG.md &&
  q add -A && q commit -qm b && q push -q -u origin feat/5-x 2>/dev/null)

fx_gh_stub <<'EOF' # PR-specific arms; repo view, actions/runs and the unhandled-call failure are testkit's
  "pr view 5 --json state,headRefName,baseRefName,labels,body")
    # $T/prbody: the whole PR body instead of the default
    jq -nc --arg b "$(cat "$T/prbody" 2>/dev/null || printf 'Closes #50\n## Review\nroute: reviewer · by: opus\nlows: 0\n')" \
      '{state: "OPEN", headRefName: "feat/5-x", baseRefName: "main", labels: [], body: $b}' ;;
  "pr checks 5 --json name"* ) echo "no checks reported on the 'feat/5-x' branch" >&2; exit 1 ;;
  "pr view 5 --json files"*) printf 'b\t1\t0\n' ;;
  "pr view 5 --json headRefOid"*) git -C "$(cat "$T/headrepo" 2>/dev/null || echo "$T/github.com/acme/tools.git")" rev-parse refs/heads/feat/5-x ;; # $T/headrepo: a fork's
  "pr diff 5 --name-only") : ;;
  "issue view 50 --json labels"*) : ;;
  "pr view 5 --json state,headRefOid,baseRefName") printf '{"state":"MERGED","headRefOid":"abc","baseRefName":"main"}' ;;
  "pr view 5 --json body"*) printf 'Closes #50\n' ;;
  "issue comment 50"*) : ;;
  "issue view 50 --json state"*) echo CLOSED ;;
EOF
export MERGE_PR_HEAD_POLLS=2 MERGE_PR_POLL_SECS=0 MERGE_PR_CI_WAIT=0
mp() { out=$(cd "$T/A" && bash "$DIR/merge-pr.sh" "$@" 2>&1); rc=$?; }
mb() { out=$(cd "$T/B" && bash "$DIR/merge-pr.sh" "$@" 2>&1); rc=$?; } # from inside B: no option (#93, #92)
c() { printf '%s' "$out" | grep -c -- "$1"; }
pushed() { git -C "$T/github.com/acme/tools.git" rev-parse refs/heads/feat/5-x; }

# cross-repo: misuse: refused before anything runs (exit 64, nothing in gh.log)
mp prep 5 -R acme; eq "cross-repo -R not owner/repo" "$rc:$(c 'not owner/repo')" "64:1"
mp prep 5 -R a/b/c; eq "cross-repo -R with two slashes" "$rc:$(c 'not owner/repo')" "64:1"
mp prep 5 -R; eq "cross-repo -R without a value" "$rc:$(c '\-R <owner/repo>')" "64:1"
mp prep 5 -C; eq "cross-repo -C without a value" "$rc:$(c '\-C <dir>')" "64:1"
mp prep 5 -C "$T/nope"; eq "cross-repo -C not a checkout" "$rc:$(c 'not a git checkout')" "64:1"
mp prep 5 -R acme/tools -C "$T/A"; eq "cross-repo -C a checkout of another repo than -R" "$rc:$(c 'is a checkout of acme/widgets, not acme/tools')" "64:1"
mp prep 5 -R acme/tools; eq "cross-repo -R, no checkout found: asks for -C" "$rc:$(c 'pass -C <checkout of acme/tools>')" "64:1"
eq "cross-repo misuse never reached gh" "$(cat "$T/gh.log" 2>/dev/null | wc -l | tr -d ' ')" 0

# cross-repo: -C (a worktree of B): B's config, B's worktrees, gh on that checkout's origin (no GH_REPO)
mp prep 5 -C "$T/Bwt"
eq "cross-repo -C: B's verify, not A's, ready" "$rc:$(c 'verify-B in Bwt'):$(c verify-A):$(c '^ready: gh pr merge 5')" "0:1:0:1"
eq "cross-repo -C alone pins gh to that checkout's origin" "$(grep -vc '^GH_REPO=acme/tools ' "$T/gh.log")" 0
: >"$T/gh.log"
# #236: the ready line is the one guard.sh accepts from the session that runs prep (CLAUDE_PROJECT_DIR): a session in
# another repo, or in no checkout, gets the gate step first; a session in the PR's repo, or none, the plain merge
gateline="^ready: merge-pr.sh gate 5 -R acme/tools -C $T/B .*then merge with the exact line it prints"
mkdir -p "$T/home"
for s in "$T/A:gate:a session in another repo" "$T/home:gate:a session in no checkout" "$T/B:plain:a session in the PR's repo" "$T/Bwt:plain:a session in a worktree of the PR's repo"; do
  sess=${s%%:*}; r=${s#*:}; want=${r%%:*}; what=${r#*:}
  out=$(cd "$T/A" && CLAUDE_PROJECT_DIR=$sess bash "$DIR/merge-pr.sh" prep 5 -C "$T/Bwt" 2>&1); rc=$?
  if [ "$want" = gate ]; then eq "ready line, $what: the gate step" "$rc:$(c "$gateline"):$(c '^ready: gh pr merge')" "0:1:0"
  else eq "ready line, $what: the plain merge" "$rc:$(c '^ready: gh pr merge 5 --merge$'):$(c 'merge-pr.sh gate')" "0:1:0"; fi
done
: >"$T/gh.log"
# a GH_REPO/WF_REPO the caller exported (the coordinator's own repo) does not leak into the -C repo's calls
out=$(cd "$T/A" && GH_REPO=acme/widgets WF_REPO=acme/widgets bash "$DIR/merge-pr.sh" prep 5 -C "$T/Bwt" 2>&1); rc=$?
eq "cross-repo -C alone overrides an inherited GH_REPO/WF_REPO" "$rc:$(c '^ready:'):$(grep -vc '^GH_REPO=acme/tools ' "$T/gh.log")" "0:1:0"
: >"$T/gh.log"
# relative file arguments still mean the caller's directory after the change into the other checkout
printf 'Closes #9\n' >"$T/A/body.md"; printf 'b\n' >"$T/A/files.txt"
eq "cross-repo issues-of: a relative file is the caller's" "$(cd "$T/A" && bash "$DIR/merge-pr.sh" issues-of body.md -C "$T/B")" 9
# #145: owner/repo#n counts for the PR's repo, the -C/-R target, never for the caller's own repo (WF_REPO the caller set)
printf 'Closes acme/tools#50\nFixes acme/widgets#9\n' >"$T/A/body2.md"
eq "cross-repo issues-of: owner/repo#n of the target counts, the caller's repo does not" "$(cd "$T/A" && WF_REPO=acme/widgets bash "$DIR/merge-pr.sh" issues-of body2.md -C "$T/B")" 50
eq "... the same from the caller's repo: only its own" "$(cd "$T/A" && WF_REPO=acme/widgets bash "$DIR/merge-pr.sh" issues-of body2.md)" 9
eq "cross-repo route --files: a relative file is the caller's" "$(cd "$T/A" && bash "$DIR/merge-pr.sh" route --files files.txt -C "$T/B" | cut -d: -f1)" lead
eq "cross-repo review-check: a relative file is the caller's" "$(cd "$T/A" && bash "$DIR/merge-pr.sh" review-check body.md -C "$T/B" 2>&1 | grep -c 'section missing')" 1
# -R and -C together, before the subcommand, any case: every gh call pinned
mp -R ACME/Tools -C "$T/B" prep 5
eq "cross-repo -R -C before the subcommand: ready, A's verify never ran" "$rc:$(c verify-A):$(c '^ready:')" "0:0:1"
eq "cross-repo -R pins every gh call to the origin's spelling (GH_REPO)" "$(grep -vc '^GH_REPO=acme/tools ' "$T/gh.log")" 0
# the last -C wins (as gh's last flag does)
mp prep 5 -C "$T/A" -C "$T/B"; eq "cross-repo -C twice: the last wins" "$rc:$(c '^ready:')" "0:1"
# -R alone: the checkout merge-pr.sh lives in (a copy inside B's main checkout, untracked and excluded)
mkdir -p "$T/B/.aw"; cp -R "$DIR" "$T/B/.aw/bin"; echo .aw/ >>"$(git -C "$T/B" rev-parse --git-common-dir)/info/exclude"
out=$(cd "$T/A" && bash "$T/B/.aw/bin/merge-pr.sh" prep 5 --repo acme/tools 2>&1); rc=$?
eq "cross-repo --repo alone finds merge-pr.sh's own checkout" "$rc:$(c '^ready:'):$(c verify-A)" "0:1:0"
# -R alone from inside B: the current checkout
out=$(cd "$T/Bwt" && bash "$DIR/merge-pr.sh" prep 5 -R acme/tools 2>&1); rc=$?
eq "cross-repo -R from a checkout of that repo, warns about the worktree cwd" "$rc:$(c '^ready:'):$(c 'WARN: cwd is the PR')" "0:1:1"

# #93: a base merge whose name list is longer than a pipe buffer and lists package.json first: wf_install runs
mkdir zz; i=0; while [ $i -lt 20000 ]; do : >"zz/$i"; i=$((i + 1)); done
echo '{"a":1}' >package.json; q add -A; q commit -qm big; q push -q origin main 2>/dev/null
rm -f "$T/install.log"
mb prep 5
eq "#93 large base merge with a package.json change: install ran, ready" "$rc:$(cat "$T/install.log" 2>/dev/null):$(c 'behind origin/main'):$(c '^ready:')" "0:install-B:1:1"
echo n >n; q add n; q commit -qm small; q push -q origin main 2>/dev/null
rm -f "$T/install.log"
mb prep 5
eq "#93 a base merge without package.json: no install" "$rc:$(cat "$T/install.log" 2>/dev/null)" "0:"

# #92: a release on main renames [Unreleased]; the clean merge moves the PR's line under the released version
printf '# Changelog\n\n## [Unreleased]\n\n## [1.0.0] - 2026-01-01\n\n### Fixed\n\n- old line\n' >CHANGELOG.md
q commit -qam release; q push -q origin main 2>/dev/null
before=$(pushed)
mb prep 5
eq "#92 misplaced line after the base merge: NOT READY, line and heading named, no verify, nothing pushed" \
  "$rc:$(c 'NOT READY #5:'):$(c '^## \[1.0.0\] - 2026-01-01 | - pr line$'):$(c 'verify-B'):$(pushed)" "1:1:1:0:$before"
mb prep 5
eq "#92 rerun, not behind any more (merge kept locally): still NOT READY" "$rc:$(c 'behind origin'):$(c '| - pr line')" "1:0:1"
(cd "$T/Bwt" && printf '# Changelog\n\n## [Unreleased]\n\n### Fixed\n\n- pr line\n\n## [1.0.0] - 2026-01-01\n\n### Fixed\n\n- old line\n' >CHANGELOG.md && q commit -qam move)
mb prep 5
eq "#92 line moved under [Unreleased] (a removed line elsewhere does not count): verified, ready" "$rc:$(c 'verify-B'):$(c '^ready:')" "0:1:1"
# a changelog without [Unreleased] is not checked (a project that does not keep one)
printf '# Changelog\n\n## [2.0.0] - 2026-02-01\n\n### Fixed\n\n- old line\n' >CHANGELOG.md
q commit -qam no-unreleased; q push -q origin main 2>/dev/null
(cd "$T/Bwt" && printf '# Changelog\n\n## [2.0.0] - 2026-02-01\n\n### Fixed\n\n- old line\n- pr line 2\n' >CHANGELOG.md && q commit -qam two && q push -q 2>/dev/null)
mb prep 5
eq "#92 no [Unreleased] heading: not checked" "$rc:$(c 'NOT READY')" "0:0"
# a PR that edits a `## ` heading itself (a release edit) is not checked
(cd "$T/Bwt" && printf '# Changelog\n\n## [Unreleased]\n\n## [2.0.0] - 2026-02-01\n\n### Fixed\n\n- old line\n- pr line 2\n- pr line 3\n' >CHANGELOG.md && q commit -qam rel && q push -q 2>/dev/null)
mb prep 5
eq "#92 a PR that adds a ## heading: not checked" "$rc:$(c 'NOT READY')" "0:0"

# #100: corrections of a released entry and the preamble pass; a pure addition under a released version needs the body line
printf '# Changelog\n\nPreamble.\n\n## [Unreleased]\n\n## [2.0.0] - 2026-02-01\n\n### Fixed\n\n- old line\n- typo lne\n' >CHANGELOG.md
q commit -qam base-100; q push -q origin main 2>/dev/null
base100=$(cat CHANGELOG.md)
cl() { (cd "$T/Bwt" && q fetch -q origin && q merge -q --no-edit -X ours origin/main >/dev/null 2>&1; printf '%s\n' "$1" >CHANGELOG.md && q commit -qam "cl $n" && q push -q 2>/dev/null); mb prep 5; }
fix=${base100/typo lne/typo line}
cl "$fix"; eq "#100 a replaced line in a released version passes" "$rc:$(c 'NOT READY'):$(c '^ready:')" "0:0:1"
cl "${fix/Preamble./Preamble, corrected.}"; eq "#100 a changed preamble line passes" "$rc:$(c 'NOT READY'):$(c '^ready:')" "0:0:1"
cl "${fix/Preamble./Preamble.
A new preamble line.}"; eq "#100 a line added to the preamble passes" "$rc:$(c 'NOT READY'):$(c '^ready:')" "0:0:1"
cl "$base100
- forgotten line" # an addition alone (next to a corrected line it would share that hunk and pass)
eq "#100 a pure addition under a released version: NOT READY, names the override" \
  "$rc:$(c '^## \[2.0.0\] - 2026-02-01 | - forgotten line$'):$(c 'Changelog: released-edit')" "1:1:1"
printf 'Closes #50\nChangelog: released-edit\n## Review\nroute: reviewer · by: opus\nlows: 0\n' >"$T/prbody"; mb prep 5
eq "#100 the same with a line-leading Changelog: released-edit: ready, the line noted" \
  "$rc:$(c '^note: CHANGELOG.md'):$(c '^## \[2.0.0\] - 2026-02-01 | - forgotten line$'):$(c '^ready:')" "0:1:1:1"
{ printf 'Closes #50\nChangelog: released-edit\n'; awk 'BEGIN { for (i = 0; i < 1500; i++) print "filler line of a long PR body, about forty bytes" }'
  printf '## Review\nroute: reviewer · by: opus\nlows: 0\n'; } >"$T/prbody"; mb prep 5
eq "#100 the body line in a PR body over 64 KB still counts (no SIGPIPE under pipefail)" "$rc:$(c '^note: CHANGELOG.md'):$(c '^ready:')" "0:1:1"
printf 'Closes #50\n## Review\nroute: reviewer · by: opus\nlows: 0\nChangelog: released-edit\n' >"$T/prbody"; mb prep 5
eq "#100 the body line inside ## Review does not count" "$rc:$(c 'NOT READY')" "1:1"
printf 'Closes #50\nsee Changelog: released-edit\n## Review\nroute: reviewer · by: opus\nlows: 0\n' >"$T/prbody"; mb prep 5
eq "#100 the body line not line-leading does not count" "$rc:$(c 'NOT READY')" "1:1"
rm -f "$T/prbody"; cl "$fix"; eq "#100 back to a correction only: ready" "$rc:$(c '^ready:')" "0:1"

# #100: the repo of a checkout (-C): probed with -R of another repo, whose refusal names what -C resolved to
probe() { mp prep 5 -R zz/zz -C "$1"; printf '%s' "$out" | sed -n 's/.* is a checkout of \(.*\), not zz\/zz$/\1/p'; }
mkrepo() { rm -rf "$T/P"; git init -q "$T/P"; }
mkrepo; git -C "$T/P" remote add origin git@gh-work:acme/Alias.git; echo 'gh-work github.com' >"$T/ssh-hosts"
eq "#100 scp-style origin on an SSH host alias of github.com" "$(probe "$T/P")" acme/Alias
mkrepo; git -C "$T/P" remote add origin git@gitlab-work:acme/other.git; echo 'gitlab-work gitlab.com' >>"$T/ssh-hosts"
: >"$T/gh.log"; FX_GH_REPO=gh/fallback
export FX_GH_REPO GH_REPO=caller/repo
eq "#100 an alias of another host is not GitHub: gh repo view in that checkout" "$(probe "$T/P")" gh/fallback
unset GH_REPO
eq "#100 the gh fallback ran in the checkout, a caller's GH_REPO not passed on" "$(grep -c '^GH_REPO= repo view --json nameWithOwner' "$T/gh.log")" 1
unset FX_GH_REPO
mkrepo; git -C "$T/P" remote add origin ssh://git@github.com/acme/viassh.git
eq "#100 ssh:// URL" "$(probe "$T/P")" acme/viassh
mkrepo; git -C "$T/P" remote add origin ssh://git@ssh.github.com:443/acme/viaport.git
eq "#100 ssh:// URL with a port, GitHub's ssh.github.com host" "$(probe "$T/P")" acme/viaport
mkrepo; git -C "$T/P" remote add origin ssh://git@github.com:22/acme/port22.git
eq "#100 ssh:// URL with a port on github.com" "$(probe "$T/P")" acme/port22
mkrepo; git -C "$T/P" remote add origin https://github.com/acme/viahttps
eq "#100 https URL without .git" "$(probe "$T/P")" acme/viahttps
mkrepo; git -C "$T/P" remote add origin git@github.com:me/fork.git; git -C "$T/P" remote add upstream https://github.com/acme/up.git
eq "#100 fork checkout: upstream, not the fork origin" "$(probe "$T/P")" acme/up
git -C "$T/P" remote add other git@gh-work:acme/chosen.git; git -C "$T/P" config remote.other.gh-resolved base
eq "#100 gh repo set-default's remote wins over upstream and origin" "$(probe "$T/P")" acme/chosen
# end to end: a fork clone of B (origin the fork, upstream B): -C pins every gh call to B, -R acme/tools accepts it
git clone -q "$T/github.com/acme/tools.git" "$T/F" 2>/dev/null; git -C "$T/F" remote rename origin upstream
git init -q --bare "$T/github.com/me/tools.git"; git -C "$T/F" remote add origin "$T/github.com/me/tools.git"
: >"$T/gh.log"; mp prep 5 -C "$T/F"
eq "#100 -C on a fork checkout: gh reached, every call on the PR's repo, not the fork" "$([ -s "$T/gh.log" ] && echo yes):$(grep -vc '^GH_REPO=acme/tools ' "$T/gh.log")" "yes:0"
mp prep 5 -R acme/tools -C "$T/F"; eq "#100 -R with -C on a fork checkout of that repo is accepted" "$(c 'is a checkout of')" 0

# #113: lib.sh's wf_repo_slug resolves a checkout as repo_slug does (one resolver)
ls_slug() { (cd "$1" && unset WF_REPO && . "$DIR/lib.sh" && wf_repo_slug); }
mkrepo; git -C "$T/P" remote add origin git@github.com:me/fork.git
eq "#113 wf_repo_slug: plain origin" "$(ls_slug "$T/P")" me/fork
git -C "$T/P" remote add upstream https://github.com/acme/up.git
eq "#113 wf_repo_slug: fork checkout names upstream" "$(ls_slug "$T/P")" acme/up
git -C "$T/P" remote add other git@gh-work:acme/chosen.git; git -C "$T/P" config remote.other.gh-resolved base
eq "#113 wf_repo_slug: gh-resolved=base on an SSH alias wins" "$(ls_slug "$T/P")" acme/chosen
mkrepo; git -C "$T/P" remote add upstream git@gitlab-work:acme/x.git; git -C "$T/P" remote add origin ssh://git@github.com/acme/o.git
eq "#113 wf_repo_slug: a non-GitHub upstream falls through to origin" "$(ls_slug "$T/P")" acme/o
eq "#113 wf_remote_for_slug: case-insensitive, upstream before origin" "$(cd "$T/P" && . "$DIR/lib.sh" && wf_remote_for_slug . ACME/O)" origin
eq "#113 wf_remote_for_slug: no remote names it" "$(cd "$T/P" && . "$DIR/lib.sh" && wf_remote_for_slug . acme/none; echo "rc=$?")" "rc=1"

# #109: prep on a fork checkout merges the PR repo's base (upstream/main), not the fork's lagging origin/main
rm -rf "$T/F" "$T/Fwt" "$T/github.com/me/tools.git"
git init -q --bare "$T/github.com/me/tools.git"
git clone -q "$T/github.com/acme/tools.git" "$T/F" 2>/dev/null; git -C "$T/F" remote rename origin upstream
git -C "$T/F" remote add origin "$T/github.com/me/tools.git"
git -C "$T/F" push -q origin upstream/main:refs/heads/main 2>/dev/null
(cd "$T/F" && q worktree add -q -b feat/5-x "$T/Fwt" upstream/feat/5-x 2>/dev/null && q -C "$T/Fwt" push -q -u origin feat/5-x 2>/dev/null)
(cd "$T/B" && echo up >up && q add up && q commit -qm up && q push -q origin main 2>/dev/null)
uptip=$(git -C "$T/github.com/acme/tools.git" rev-parse main)
forkmain=$(git -C "$T/github.com/me/tools.git" rev-parse main)
echo "$T/github.com/me/tools.git" >"$T/headrepo"
mp prep 5 -C "$T/F"
eq "#109 fork prep: merges upstream/main, ready" "$rc:$(c 'behind upstream/main: merging it in'):$(c '^ready:')" "0:1:1"
eq "#109 fork prep: the pushed fork head contains the upstream base" "$(git -C "$T/github.com/me/tools.git" merge-base --is-ancestor "$uptip" refs/heads/feat/5-x && echo yes)" yes
eq "#109 fork prep: the fork's main untouched, the upstream head untouched" "$(git -C "$T/github.com/me/tools.git" rev-parse main):$(git -C "$T/github.com/acme/tools.git" merge-base --is-ancestor "$uptip" refs/heads/feat/5-x && echo moved)" "$forkmain:"
mp prep 5 -C "$T/F"
eq "#109 fork prep rerun: up to date with upstream/main though the fork's main lags" "$rc:$(c 'up to date with upstream/main')" "0:1"
git -C "$T/F" config remote.upstream.url /nowhere/tools.git
(cd "$T/F" && GH_REPO=acme/tools bash "$DIR/merge-pr.sh" prep 5 >"$T/o" 2>&1); rc=$?; out=$(cat "$T/o")
eq "#109 no remote names the PR repo: falls back to origin, says so" "$(c 'note: no remote names acme/tools: base from origin/main'):$(c 'up to date with origin/main\|behind origin/main')" "1:1"
git -C "$T/F" config remote.upstream.url "$T/github.com/acme/nope.git"
mp prep 5 -C "$T/F"
eq "#109 base fetch fails: dies, nothing pushed" "$rc:$(c 'fetch failed')" "64:1"
rm -f "$T/headrepo"

# cross-repo: after: B's main checkout and config, the coordinator's directory kept, B's issue log removed, A's kept
mkdir -p "$WF_ISSUE_LOG_DIR/acme/tools" "$WF_ISSUE_LOG_DIR/acme/widgets"
echo x >"$WF_ISSUE_LOG_DIR/acme/tools/50.md"; echo x >"$WF_ISSUE_LOG_DIR/acme/widgets/50.md"
# #233: B's merge-gate record of PR 5 goes with the merge, A's record of its own PR 5 stays
mkdir -p "$WF_GATE_DIR/acme/tools" "$WF_GATE_DIR/acme/widgets"; echo abc >"$WF_GATE_DIR/acme/tools/5"; echo abc >"$WF_GATE_DIR/acme/widgets/5"
: >"$T/gh.log"
mp after 5 "done" -R acme/tools -C "$T/Bwt"
eq "#233 cross-repo after: B's gate record removed, A's kept" "$([ -f "$WF_GATE_DIR/acme/tools/5" ] && echo kept || echo gone):$([ -f "$WF_GATE_DIR/acme/widgets/5" ] && echo kept || echo gone)" "gone:kept"
eq "cross-repo after: B's after-merge in B's main checkout, keeps the caller's directory" "$(c "after-B in B on main keep=$T/A$"):$(c after-A)" "1:0"
eq "cross-repo after: summary posted to B's issue" "$(grep -c '^GH_REPO=acme/tools issue comment 50' "$T/gh.log")" 1
eq "cross-repo after: B's coordination log removed, A's kept" "$([ -f "$WF_ISSUE_LOG_DIR/acme/tools/50.md" ] && echo kept || echo gone):$([ -f "$WF_ISSUE_LOG_DIR/acme/widgets/50.md" ] && echo kept || echo gone)" "gone:kept"
eq "cross-repo after: the sweep ran over B's worktrees" "$(c "kept $T/Bwt (feat/5-x)")" 1

fx_done merge-pr-cross
