#!/usr/bin/env bash
# Tests for release.sh and changelog.py (#119), against a local bare origin (gh stubbed). Run: bash bin/test-release.sh
set -u
DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=testkit.sh
. "$DIR/testkit.sh" # $T, isolation, pinned git (main, no background gc), gh stub, eq
export RELEASE_POLL=0 RELEASE_CI_TIMEOUT=3
# pinned commit dates: two repos with the same content then get the same shas, always (not only when the suite runs fast
# enough to share a second), so a fixture keyed on a sha that outlives its repo (#241) fails here every time. Every commit and tag
# now shares one date: nothing in release.sh or this suite may order by date.
export GIT_AUTHOR_DATE="2026-01-01T00:00:00 +0000" GIT_COMMITTER_DATE="2026-01-01T00:00:00 +0000"
mkdir -p "$T/released"

# CI runs: $T/ci-<sha> or $T/ci holds the conclusion every run has (default success; "running": in progress; "none":
# no runs; "fail": unreadable). Releases: $T/released/<tag> exists once created.
fx_gh_stub <<'EOF'
  "api repos/{owner}/{repo}/actions/runs?head_sha="*)
    sha=${2#*head_sha=}; sha=${sha%%&*}
    if [ -f "$T/runs-$sha" ]; then cat "$T/runs-$sha"; exit 0; fi # raw JSON
    # $T/runsq-<sha> (or $T/runsq-any for a sha without a ci-<sha> file): one fixture name per call, the last one stays
    q=$T/runsq-$sha; [ -f "$q" ] || { [ ! -f "$T/ci-$sha" ] && q=$T/runsq-any; }
    if [ -f "$q" ]; then
      f=$(head -1 "$q"); [ "$(wc -l <"$q")" -le 1 ] || { tail -n +2 "$q" >"$q.t"; mv "$q.t" "$q"; }
      cat "$T/fx-$f"; exit 0
    fi
    c=$(cat "$T/ci-$sha" 2>/dev/null || cat "$T/ci" 2>/dev/null || echo success)
    case "$c" in
      none) echo '{"workflow_runs":[]}' ;;
      running) echo '{"workflow_runs":[{"name":"test","status":"in_progress","conclusion":null}]}' ;;
      fail) echo "HTTP 502" >&2; exit 1 ;;
      *) printf '{"workflow_runs":[{"name":"test","status":"completed","conclusion":"%s"}]}\n' "$c" ;;
    esac ;;
  "api repos/{owner}/{repo}/actions/runs/"*"/jobs"*) # $T/jobs-<run id>: the jobs of its latest attempt; none: unreadable
    id=${2#*actions/runs/}; id=${id%%/*}; [ -f "$T/jobs-$id" ] || { echo "HTTP 404" >&2; exit 1; }; cat "$T/jobs-$id" ;;
  "run rerun "*) [ ! -f "$T/rerunfail" ] || { echo "HTTP 403: run is already running" >&2; exit 1; }; echo "$3" >>"$T/reruns" ;;
  "api repos/{owner}/{repo} --jq .id") [ ! -f "$T/relfail" ] || { echo "HTTP 404" >&2; exit 1; }; echo 1 ;; # $T/relfail: unreadable
  "release view "*) [ -f "$T/released/$3" ] || { echo "release not found" >&2; exit 1; }; echo "https://github.com/acme/widgets/releases/tag/$3" ;;
  "release create "*)
    while [ $# -gt 0 ]; do [ "$1" != --notes-file ] || cp "$2" "$T/notes.md"; shift; done
    touch "$T/released/$(sed -n '$s/.* release create \([^ ]*\).*/\1/p' "$T/gh.log")" ;;
EOF

R="$T/r"
new_repo() { # new_repo <changelog text>: a fresh bare origin and a clone at $R/main, on main, pushed
  rm -rf "$R"; mkdir -p "$R/seed"
  git init -q --bare "$R/origin.git"
  (cd "$R/seed" && git init -q && printf '%s' "$1" >CHANGELOG.md && git add -A && git commit -qm init &&
    git remote add origin "$R/origin.git" && git push -q origin main) || exit 1
  if [ -n "${2:-}" ]; then git -C "$R/seed" tag -a "$2" -m "$2" && git -C "$R/seed" push -q origin --tags || exit 1; fi
  git clone -q "$R/origin.git" "$R/main" 2>/dev/null
  rm -f "$T/ci" "$T"/ci-* "$T"/runs-* "$T"/runsq-* "$T/released"/* "$T/notes.md" "$T/gh.log" # every sha-keyed fixture dies with its repo (#241)
}
rel() { (cd "$R/main" && bash "$DIR/release.sh" --date 2026-01-02 "$@" 2>&1); }
refused() { rel --dry-run "$@" | grep '^release.sh: refused: ' | sed 's/^release.sh: refused: //'; } # always --dry-run: a probe that is not refused must not release
first() { awk 'NR == 1'; }

CL='# Changelog

Preamble.

## [Unreleased]

### Fixed

- a fix
  over two lines

### Added

- a feature

### Fixed

- a second fix
- a fix
  over two lines

### Changed

### Breaking

- gone: do this

## [1.2.3] - 2026-01-01

### Fixed

- old
'

# --- changelog.py
printf '%s' "$CL" >"$T/cl.md"
eq "bump: Breaking -> major" "$(python3 "$DIR/changelog.py" bump "$T/cl.md")" "major a Breaking entry"
eq "latest" "$(python3 "$DIR/changelog.py" latest "$T/cl.md")" "1.2.3"
printf '## [Unreleased]\n\n### Fixed\n\n- f\n\n### Added\n\n- a\n' >"$T/b.md"
eq "bump: Added -> minor" "$(python3 "$DIR/changelog.py" bump "$T/b.md")" "minor Added entries, no Breaking"
printf '## [Unreleased]\n\n### Fixed\n\n- f\n\n### Security\n\n- s\n' >"$T/b.md"
eq "bump: Fixed and Security -> patch" "$(python3 "$DIR/changelog.py" bump "$T/b.md")" "patch Fixed, Security entries only"
printf '## [Unreleased]\n\n### Fixed\n\n- f\n\n### Docs\n\n- d\n' >"$T/b.md"
eq "bump: an unknown subsection -> minor" "$(python3 "$DIR/changelog.py" bump "$T/b.md")" "minor unknown subsection Docs counted as minor"
printf '## [Unreleased]\n\n### Added\n\n## [1.0.0] - 2026-01-01\n\n- x\n' >"$T/b.md"
python3 "$DIR/changelog.py" bump "$T/b.md"; eq "bump: only empty subsections -> exit 3" "$?" 3
python3 "$DIR/changelog.py" cut "$T/cl.md" 2.0.0 2026-01-02
want='# Changelog

Preamble.

## [Unreleased]

## [2.0.0] - 2026-01-02

### Breaking

- gone: do this

### Fixed

- a fix
  over two lines
- a second fix

### Added

- a feature

## [1.2.3] - 2026-01-01

### Fixed

- old
'
eq "cut: Breaking first, duplicates merged and dropped, empty subsection gone, rest kept" "$(cat "$T/cl.md")" "$(printf '%s' "$want")"
eq "cut: the file still ends in one newline" "$(tail -c 5 "$T/cl.md" | od -An -c | tr -d ' ')" 'old\n'
eq "notes <version>" "$(python3 "$DIR/changelog.py" notes "$T/cl.md" 1.2.3)" "$(printf '### Fixed\n\n- old')"
printf '## [Unreleased]\n\n### Fixed\n\n- f\n' >"$T/b.md"; python3 "$DIR/changelog.py" cut "$T/b.md" 1.0.0 2026-01-02
eq "cut: Unreleased as the last section" "$(cat "$T/b.md")" "$(printf '## [Unreleased]\n\n## [1.0.0] - 2026-01-02\n\n### Fixed\n\n- f')"

# --- refusals
new_repo "$CL" v1.2.3
eq "dry run: the plan's first line" "$(rel --dry-run | first)" "release.sh: v1.2.3 -> v2.0.0 (cut: a Breaking entry) on main at $(git -C "$R/main" rev-parse --short HEAD)"
eq "dry run: exit 0, nothing changed" "$(rel --dry-run >/dev/null; echo $?):$(git -C "$R/main" status --short):$(git -C "$R/main" tag -l v2*):$(git -C "$R/origin.git" log --format=%s -1 main)" "0:::init"
eq "dry run: no release created" "$(grep -c 'release create' "$T/gh.log")" 0
eq "dry run: the notes are the cleaned section" "$(rel --dry-run | sed -n '/^  notes:/,$p' | sed -n 2,4p)" "$(printf '    ### Breaking\n    \n    - gone: do this')"
eq "--bump overrides" "$(rel --dry-run --bump patch | first)" "release.sh: v1.2.3 -> v1.2.4 (cut: a Breaking entry; overridden to patch) on main at $(git -C "$R/main" rev-parse --short HEAD)"
eq "--version overrides" "$(rel --dry-run --version v3.0.0 | first | cut -d' ' -f2-11)" "v1.2.3 -> v3.0.0 (cut: a Breaking entry; overridden to v3.0.0)"
eq "--version not above the latest" "$(refused --dry-run --version 1.2.3)" "$(printf 'v1.2.3 is not above the latest version v1.2.3\ntag v1.2.3 exists already')"
eq "--bump and --version together: usage" "$(rel --bump major --version 1.0.0 >/dev/null; echo $?)" 64
git -C "$R/main" switch -q -c feat/x
eq "refuses another branch" "$(refused)" "on branch 'feat/x', not the default branch 'main'"
git -C "$R/main" switch -q main
: >"$R/main/stray"
eq "refuses an untracked file" "$(refused)" "the working tree is not clean (git status --short)"
rm "$R/main/stray"
(cd "$R/seed" && echo x >x && git add x && git commit -qm x && git push -q origin main)
eq "refuses a branch behind origin" "$(refused)" "behind origin/main: git pull --ff-only"
git -C "$R/main" pull -q --ff-only
(cd "$R/main" && echo y >y && git add y && git commit -qm y)
eq "refuses unpushed commits" "$(refused)" "ahead of origin/main: unpushed commits"
git -C "$R/main" push -q origin main
h=$(git -C "$R/main" rev-parse HEAD)
echo failure >"$T/ci"; eq "refuses red CI on HEAD" "$(refused)" "CI is red on HEAD ${h:0:7}: test: failure"
echo running >"$T/ci"; eq "refuses running CI" "$(refused)" "CI is still running on HEAD ${h:0:7}: rerun when it is done"
echo none >"$T/ci"; eq "refuses no CI run" "$(refused)" "no CI run on HEAD ${h:0:7} (wait for it, or --no-ci for a repo without CI)"
eq "--no-ci skips it" "$(rel --dry-run --no-ci | tail -1)" "release.sh: dry run, nothing changed"
echo cancelled >"$T/ci"; eq "refuses cancelled CI" "$(refused)" "CI was cancelled on HEAD ${h:0:7} (test: cancelled): rerun the workflow, then release.sh"
printf '%s' '{"workflow_runs":[{"workflow_id":1,"name":"test","status":"completed","conclusion":"cancelled","created_at":"2026-01-01T10:00:00Z"},{"workflow_id":1,"name":"test","status":"completed","conclusion":"success","created_at":"2026-01-01T11:00:00Z"},{"workflow_id":2,"name":"lint","status":"completed","conclusion":"success","created_at":"2026-01-01T09:00:00Z"}]}' >"$T/runs-$h"
eq "the newest run per workflow counts" "$(refused --dry-run)" ""
printf '%s' '{"workflow_runs":[{"workflow_id":1,"head_branch":"feat/x","name":"test","status":"completed","conclusion":"failure","created_at":"2026-01-01T12:00:00Z"},{"workflow_id":1,"head_branch":"main","name":"test","status":"completed","conclusion":"success","created_at":"2026-01-01T11:00:00Z"}]}' >"$T/runs-$h"
eq "a pull request run on the same sha does not count" "$(refused --dry-run)" ""
printf '%s' '{"workflow_runs":[{"id":7,"workflow_id":1,"event":"push","name":"test","status":"completed","conclusion":"failure","created_at":"2026-01-01T12:00:00Z"},{"workflow_id":1,"event":"push","name":"test","status":"completed","conclusion":"success","created_at":"2026-01-01T11:00:00Z"}]}' >"$T/runs-$h"
printf '%s' '{"workflow_runs":[{"id":7,"workflow_id":1,"event":"push","name":"test","status":"completed","conclusion":"failure","created_at":"2026-01-01T10:00:00Z"},{"workflow_id":1,"event":"schedule","name":"test","status":"completed","conclusion":"success","created_at":"2026-01-01T11:00:00Z"}]}' >"$T/runs-$h"
eq "a newer schedule run hides no red push run" "$(refused --dry-run)" "CI is red on HEAD ${h:0:7}: test: failure (run 7)"
printf '%s' '{"workflow_runs":[{"id":7,"workflow_id":1,"event":"push","name":"test","status":"completed","conclusion":"failure","created_at":"2026-01-01T12:00:00Z"},{"workflow_id":1,"event":"push","name":"test","status":"completed","conclusion":"success","created_at":"2026-01-01T11:00:00Z"}]}' >"$T/runs-$h"
eq "the newest run names its id" "$(refused --dry-run)" "CI is red on HEAD ${h:0:7}: test: failure (run 7)"
rm "$T/runs-$h"
echo fail >"$T/ci"; eq "refuses unreadable CI" "$(refused)" "cannot read the CI runs of HEAD ${h:0:7} (gh auth status?)"
rm "$T/ci"
mkdir -p "$R/main/.claude" && echo 'wf_release_check() { echo "no v$1 today"; return 1; }' >"$R/main/.claude/issue-workflow.sh"
(cd "$R/main" && git add -A && git commit -qm hook && git push -q origin main)
eq "refuses what wf_release_check refuses" "$(refused)" "wf_release_check: no v2.0.0 today"
eq "a refusing hook's text once" "$(rel | grep -c 'no v2.0.0 today')" 1
(cd "$R/main" && git rm -q .claude/issue-workflow.sh && git commit -qm unhook && git push -q origin main)
git -C "$R/main" tag v2.0.0
eq "refuses an existing tag" "$(refused)" "tag v2.0.0 exists already"
git -C "$R/main" tag -d v2.0.0 >/dev/null
new_repo '# Changelog

## [Unreleased]

### Added

## [1.0.0] - 2026-01-01

- x
' v1.0.0
touch "$T/released/v1.0.0"
eq "refuses an empty Unreleased" "$(refused)" "## [Unreleased] in CHANGELOG.md has no entries: nothing to release"
eq "empty Unreleased: exit 1" "$(rel >/dev/null; echo $?)" 1

new_repo '# Changelog

## [Unreleased]

### Fixed

- first
'
eq "first release is 1.0.0" "$(rel --dry-run | first | cut -d' ' -f2-5)" "v1.0.0 (cut: first release)"
eq "first release: --bump does not apply" "$(rel --dry-run --bump major | first | cut -d' ' -f2-7)" "v1.0.0 (cut: first release; --bump ignored)"

echo "gh-fork github.com" >"$T/ssh-hosts" # scp-style with an SSH alias: the ssh stub resolves it, a fetch fails at once
git -C "$R/main" remote add fork gh-fork:acme/fork.git
rm -f "$T/gh.log"; RELEASE_REMOTE=fork rel --dry-run >/dev/null
eq "gh runs against the remote's repo" "$(grep -c '^GH_REPO=acme/fork api repos' "$T/gh.log")" 1
eq "default remote: a local path names no repo" "$(rm -f "$T/gh.log"; rel --dry-run >/dev/null; grep -c '^GH_REPO= api repos' "$T/gh.log")" 1

# --- changelog.py: paragraphs, blank lines inside an entry, code fences
printf '%s\n' '## [Unreleased]' '' '### Breaking' '' '- removed X' '' '  Run this after:' '' '  ```sh' '  a' '' '  ### not a heading' '  ```' '- tight one' '- tight two' '' 'A paragraph.' '' '### Fixed' '' '- f' >"$T/p.md"
pwant=$(printf '%s\n' '### Breaking' '' '- removed X' '' '  Run this after:' '' '  ```sh' '  a' '' '  ### not a heading' '  ```' '' '- tight one' '- tight two' '' 'A paragraph.' '' '### Fixed' '' '- f')
eq "notes keep paragraphs, blank lines and fences" "$(python3 "$DIR/changelog.py" notes "$T/p.md")" "$pwant"
printf '%s\n' '## [Unreleased]' '' '### Fixed' '' '- the flag' '  ```--x``` now works' '' '### Breaking' '' '- gone' >"$T/p.md"
eq "inline code that starts a line opens no fence" "$(python3 "$DIR/changelog.py" bump "$T/p.md")" "major a Breaking entry"
printf '%s\n' '## [Unreleased]' '' '### Fixed' '' '- f' '  ~~~' '  ### in a tilde fence' '  ~~~' >"$T/p.md"
eq "a ~~~ fence hides a heading" "$(python3 "$DIR/changelog.py" bump "$T/p.md")" "patch Fixed entries only"
printf '%s\n' '## [Unreleased]' '' '### Fixed' '' '- foo' '  ```sh' '  x' '- bar' '' '### Breaking' '' '- removed' >"$T/p.md"
printf '%s\n' '## [Unreleased]' '' '### Fixed' '' '- foo' '  ```sh' '  x' '```' '' '### Breaking' '' '- removed' >"$T/p.md"
eq "a column-0 closer closes an indented fence" "$(python3 "$DIR/changelog.py" bump "$T/p.md")" "major a Breaking entry"
printf '## [Unreleased]\n\n### Fixed\n\n- make\n  ```make\n\tcc -o x\n  ### not a heading\n  ```\n' >"$T/p.md"
eq "a tab-indented code line stays in its fence" "$(python3 "$DIR/changelog.py" bump "$T/p.md")" "patch Fixed entries only"
eq "a tab stays a tab" "$(python3 "$DIR/changelog.py" notes "$T/p.md" | grep -c "$(printf '^\tcc -o x$')")" 1
printf '%s\n' '## [Unreleased]' '' '### Fixed' '' '- foo' '  ```sh' '  x' '- bar' '' '### Breaking' '' '- removed' >"$T/p.md"
eq "an unclosed fence ends with its list item" "$(python3 "$DIR/changelog.py" bump "$T/p.md")" "major a Breaking entry"

# --- a commit that fails leaves nothing behind
new_repo "$CL" v1.2.3
printf '#!/bin/sh\nexit 1\n' >"$R/main/.git/hooks/pre-commit"; chmod +x "$R/main/.git/hooks/pre-commit"
eq "commit fails: CHANGELOG restored" "$(rel | tail -1):$(git -C "$R/main" status --short)" "release.sh: commit failed: CHANGELOG.md restored:"
rm "$R/main/.git/hooks/pre-commit"

# --- a release
new_repo "$CL" v1.2.3
out=$(rel); rc=$?
h=$(git -C "$R/origin.git" rev-parse main)
eq "release: exit 0" "$rc" 0
eq "release: the last line names the URL" "$(printf '%s\n' "$out" | tail -1)" "release.sh: released v2.0.0 https://github.com/acme/widgets/releases/tag/v2.0.0"
eq "release: the commit on origin" "$(git -C "$R/origin.git" log --format=%s -1 main)" "chore(release): v2.0.0"
eq "release: only CHANGELOG.md changed" "$(git -C "$R/origin.git" diff --name-only main~1 main)" CHANGELOG.md
eq "release: CHANGELOG cut" "$(git -C "$R/origin.git" show main:CHANGELOG.md)" "$(printf '%s' "$want")"
eq "release: annotated tag on origin at the commit" "$(git -C "$R/origin.git" cat-file -t v2.0.0):$(git -C "$R/origin.git" rev-parse 'v2.0.0^{commit}')" "tag:$h"
eq "release: gh release create" "$(grep 'release create' "$T/gh.log" | sed 's/ --notes-file .*//')" "GH_REPO= release create v2.0.0 --verify-tag --title v2.0.0"
eq "release: notes" "$(cat "$T/notes.md")" "$(python3 "$DIR/changelog.py" notes "$R/main/CHANGELOG.md" 2.0.0)"
eq "release: the tree stays clean" "$(git -C "$R/main" status --short)" ""

# --- CI red on the release commit: no tag; a rerun resumes once it is green
new_repo "$CL" v1.2.3
# the release commit's sha is known only after the commit: red for every sha but the current HEAD
echo failure >"$T/ci"; echo success >"$T/ci-$(git -C "$R/main" rev-parse HEAD)"
out=$(rel); rc=$?
eq "red release commit: exit 1, no tag" "$rc:$(git -C "$R/origin.git" tag -l v2.0.0)" "1:"
eq "red release commit: says so" "$(printf '%s\n' "$out" | tail -1 | cut -c1-38)" "release.sh: CI is red on $(git -C "$R/main" rev-parse --short HEAD) (test"
rm "$T/ci"
eq "resume: the plan" "$(rel --dry-run | first | cut -d' ' -f2-5)" "v2.0.0 (tag) on main"
out=$(rel); rc=$?
eq "resume: tags and releases" "$rc:$(git -C "$R/origin.git" rev-parse 'v2.0.0^{commit}'):$(ls "$T/released")" "0:$(git -C "$R/main" rev-parse HEAD):v2.0.0"
eq "resume: one release commit only" "$(git -C "$R/origin.git" log --format=%s main | grep -c '^chore(release)')" 1
eq "after a release: nothing to do" "$(refused)" "## [Unreleased] in CHANGELOG.md has no entries: nothing to release"

eq "after a release: --version prints no plan" "$(rel --version 3.0.0 | grep -c '^release.sh: v')" 0

# --- the tag exists, the GitHub release does not
rm "$T/released/v2.0.0"
touch "$T/relfail"
eq "an unreadable release state refuses" "$(refused --dry-run)" "$(printf "cannot read the GitHub release of v2.0.0 (gh auth status?)")"
rm "$T/relfail"
eq "resume: release only" "$(rel | tail -1):$(ls "$T/released")" "release.sh: released v2.0.0 https://github.com/acme/widgets/releases/tag/v2.0.0:v2.0.0"

# --- the tag is local only (its push failed), no GitHub release
new_repo "$CL" v1.2.3
(cd "$R/main" && python3 "$DIR/changelog.py" cut CHANGELOG.md 2.0.0 2026-01-02 && git commit -qam "chore(release): v2.0.0" && git push -q origin main && git tag -a v2.0.0 -m v2.0.0)
eq "resume: --version does not apply" "$(refused --version 3.0.0)" "resuming v2.0.0: --bump and --version do not apply (the version is in CHANGELOG.md already)"
eq "resume: pushes the tag, then releases" "$(rel | tail -1):$(git -C "$R/origin.git" cat-file -t v2.0.0)" "release.sh: released v2.0.0 https://github.com/acme/widgets/releases/tag/v2.0.0:tag"

# --- commits after an untagged release commit: refused, finished by hand
new_repo "$CL" v1.2.3
echo cancelled >"$T/ci"; echo success >"$T/ci-$(git -C "$R/main" rev-parse HEAD)"
eq "cancelled release commit: exit 1, no tag" "$(rel >/dev/null; echo $?):$(git -C "$R/origin.git" tag -l v2.0.0)" "1:"
relc=$(git -C "$R/main" rev-parse HEAD)
(cd "$R/main" && echo fix >fix && git add fix && git commit -qm fix && git push -q origin main)
rm "$T/ci"
eq "commits after the release commit: refused" "$(refused --dry-run)" "$(printf "v2.0.0's release commit ${relc:0:7} has no tag and commits came after it: finish it by hand (docs/releasing.md, \"Finishing by hand\")")"

# --- no CI run ever shows up on the release commit: fail after the grace period, --no-ci resumes
new_repo "$CL" v1.2.3
echo none >"$T/ci"; echo success >"$T/ci-$(git -C "$R/main" rev-parse HEAD)"
eq "no run on the release commit: --no-ci advice" "$(RELEASE_CI_GRACE=2 rel | tail -1 | sed 's/.*: rerun/rerun/')" "rerun release.sh --no-ci"
eq "--no-ci resumes, the plan has no CI wait" "$(rel --dry-run --no-ci | sed -n 2p | cut -d' ' -f4-5)" "(resume): tag"
eq "--no-ci resumes" "$(rel --no-ci | tail -1 | cut -d' ' -f1-3)" "release.sh: released v2.0.0"

# --- the GitHub release failed, then a PR added an entry: the old release is finished first
rm "$T/released/v2.0.0"
(cd "$R/main" && printf '## [Unreleased]\n\n### Fixed\n\n- later\n\n%s' "$(sed 1,4d CHANGELOG.md)" >CHANGELOG.md && git commit -qam later && git push -q origin main)
rm "$T/ci"
eq "release first, then the cut" "$(rel | tail -1 | cut -d' ' -f1-3):$(rel --dry-run | first | cut -d' ' -f2-4)" "release.sh: released v2.0.0:v2.0.0 -> v2.0.1"

# --- a runner-less cancel (#207): GitHub dropped a job from the queue without a runner; proven by the jobs API only
J_OK='{"name":"test (ubuntu-latest)","conclusion":"success","runner_name":"GitHub Actions 1","steps":[{"name":"x"}],"created_at":"2026-01-01T10:00:00Z","completed_at":"2026-01-01T10:04:00Z"}'
J_RL='{"name":"test (macos-latest)","conclusion":"cancelled","runner_name":"","runner_id":0,"steps":[],"created_at":"2026-01-01T10:00:00Z","completed_at":"2026-01-01T10:15:00Z"}'
jobs() { local IFS=,; printf '{"total_count":%s,"jobs":[%s]}' $# "$*" >"$T/jobs-7"; }
run7() { printf '{"workflow_runs":[{"id":7,"run_attempt":%s,"workflow_id":1,"event":"push","name":"test","status":"%s","conclusion":%s,"created_at":"2026-01-01T10:00:00Z"}]}' "$1" "$2" "$3"; }
run7 1 completed '"failure"' >"$T/fx-rl1"; run7 2 completed '"failure"' >"$T/fx-rl2"
run7 2 queued null >"$T/fx-run"; run7 2 completed '"success"' >"$T/fx-ok"
new_repo "$CL" v1.2.3
h=$(git -C "$R/main" rev-parse HEAD); cp "$T/fx-rl1" "$T/runs-$h"; jobs "$J_OK" "$J_RL"
eq "HEAD: a runner-less cancel is named, with the rerun command" "$(refused)" "CI on HEAD ${h:0:7} was dropped by GitHub before a runner took it (test: cancelled without a runner (run 7, attempt 1); a runner-less cancel, not a test failure): gh run rerun 7 --failed, then release.sh when it is green"
eq "HEAD: the check reruns nothing" "$(cat "$T/reruns" 2>/dev/null)" ""
red7="CI is red on HEAD ${h:0:7}: test: failure (run 7)"
jobs "$J_OK" "$(jq -c '.completed_at = "2026-01-01T10:05:00Z"' <<<"$J_RL")"; eq "cancelled after 5 min in the queue: red" "$(refused)" "$red7"
jobs "$J_OK" "$(jq -c '.steps = [{"name":"x"}]' <<<"$J_RL")"; eq "a cancel with steps (a timeout): red" "$(refused)" "$red7"
jobs "$J_OK" "$(jq -c '.runner_name = "GitHub Actions 2"' <<<"$J_RL")"; eq "a cancel with a runner: red" "$(refused)" "$red7"
jobs "$J_OK" "$(jq -c 'del(.runner_name)' <<<"$J_RL")"; eq "no runner_name field: no proof, red" "$(refused)" "$red7"
jobs "$J_OK" "$(jq -c 'del(.completed_at)' <<<"$J_RL")"; eq "no completed_at: no proof, red" "$(refused)" "$red7"
jobs "$(jq -c '.conclusion = "failure"' <<<"$J_OK")" "$J_RL"; eq "a real failure next to it: red" "$(refused)" "$red7"
jobs "$J_OK"; eq "no failing job at all: red" "$(refused)" "$red7"
rm "$T/jobs-7"; eq "jobs unreadable: red" "$(refused)" "$red7"
jobs "$J_OK" "$J_RL"; run7 1 completed '"cancelled"' >"$T/runs-$h"
eq "the run itself cancelled (a newer push's concurrency group): cancelled as before" "$(refused)" "CI was cancelled on HEAD ${h:0:7} (test: cancelled (run 7)): rerun the workflow, then release.sh"
cp "$T/fx-rl1" "$T/runs-$h"
jobs "$J_OK" "$J_RL"
printf '%s' '{"workflow_runs":[{"id":7,"run_attempt":1,"workflow_id":1,"event":"push","name":"test","status":"completed","conclusion":"failure","created_at":"2026-01-01T10:00:00Z"},{"id":8,"run_attempt":1,"workflow_id":2,"event":"push","name":"lint","status":"completed","conclusion":"failure","created_at":"2026-01-01T10:00:00Z"}]}' >"$T/runs-$h"
printf '{"jobs":[%s]}' "$(jq -c '.conclusion = "failure" | .runner_name = "r" | .steps = [{}]' <<<"$J_OK")" >"$T/jobs-8"
eq "one runner-less run, one red run: red" "$(refused)" "CI is red on HEAD ${h:0:7}: test: failure (run 7), lint: failure (run 8)"
rm "$T/runs-$h"

# the wait for CI on the release commit: one rerun on attempt 1, then the rerun decides
relcommit() { (cd "$R/main" && python3 "$DIR/changelog.py" cut CHANGELOG.md 2.0.0 2026-01-02 && git commit -qam "chore(release): v2.0.0" && git push -q origin main); git -C "$R/main" rev-parse HEAD; }
new_repo "$CL" v1.2.3; rm -f "$T/reruns"; relc=$(relcommit)
printf '%s\n' rl1 rl1 run ok >"$T/runsq-$relc"
out=$(rel)
eq "resume: rerun once (the lagging runs list reruns nothing), then tag and release" "$(printf '%s\n' "$out" | grep -c 'rerun started'):$(cat "$T/reruns"):$(git -C "$R/origin.git" tag -l v2.0.0):$(printf '%s\n' "$out" | tail -1 | cut -d' ' -f1-3)" "1:7:v2.0.0:release.sh: released v2.0.0"
eq "the rerun line" "$(printf '%s\n' "$out" | grep 'rerun started')" "release.sh: run 7 on ${relc:0:7} got no runner (runner-less cancel): rerun started"
new_repo "$CL" v1.2.3; rm -f "$T/reruns"; relc=$(relcommit)
printf '%s\n' rl1 run rl2 >"$T/runsq-$relc"
out=$(rel); rc=$?
eq "dropped again on attempt 2: exit 1, no tag, one rerun" "$rc:$(git -C "$R/origin.git" tag -l v2.0.0):$(cat "$T/reruns")" "1::7"
eq "dropped again: the message" "$(printf '%s\n' "$out" | tail -1)" "release.sh: CI on ${relc:0:7} was dropped by GitHub before a runner took it again (test: cancelled without a runner (run 7, attempt 2); a runner-less cancel, not a test failure): no tag created. Re-run it (gh run rerun 7 --failed), then release.sh: it resumes while HEAD is still ${relc:0:7}"
rm -f "$T/reruns"; printf '%s\n' rl2 >"$T/runsq-$relc"
eq "resume on attempt 2: no rerun, exit 1" "$(rel >/dev/null; echo $?):$(cat "$T/reruns" 2>/dev/null)" "1:"
run7 1 completed '"cancelled"' >"$T/fx-cc"; printf '%s\n' cc >"$T/runsq-$relc"; rm -f "$T/reruns"
eq "the wait: a run cancelled by a newer push is not rerun" "$(rel >/dev/null; echo $?):$(cat "$T/reruns" 2>/dev/null)" "1:"
printf '%s\n' rl1 >"$T/runsq-$relc"; touch "$T/rerunfail"
out=$(rel); rc=$?; rm "$T/rerunfail"
eq "a refused rerun: exit 1, no tag, named" "$rc:$(git -C "$R/origin.git" tag -l v2.0.0):$(printf '%s\n' "$out" | tail -1 | grep -c 'its rerun was refused (HTTP 403: run is already running')" "1::1"
printf '%s\n' rl1 ok >"$T/runsq-$relc"
eq "resume after that: rerun, green, released" "$(rel | tail -1 | cut -d' ' -f1-3):$(git -C "$R/origin.git" tag -l v2.0.0)" "release.sh: released v2.0.0:v2.0.0"
# a cut: HEAD green, the new release commit gets a runner-less cancel
new_repo "$CL" v1.2.3; rm -f "$T/reruns"; echo success >"$T/ci-$(git -C "$R/main" rev-parse HEAD)"
printf '%s\n' rl1 ok >"$T/runsq-any"
eq "cut: rerun once, then tag and release" "$(rel | tail -1 | cut -d' ' -f1-3):$(cat "$T/reruns"):$(git -C "$R/origin.git" tag -l v2.0.0)" "release.sh: released v2.0.0:7:v2.0.0"
rm -f "$T/runsq-any"

fx_done release
