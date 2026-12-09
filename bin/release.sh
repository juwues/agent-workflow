#!/usr/bin/env bash
# Cut a release from the default branch (#119; the procedure and the version rules: docs/releasing.md).
#
#   release.sh [--dry-run] [--bump major|minor|patch | --version X.Y.Z] [--date YYYY-MM-DD] [--no-ci]
#
# Run from a checkout of the repo (the main checkout here). It reads `## [Unreleased]` of CHANGELOG.md, proposes the
# bump (a Breaking entry: major; Added, Changed, Deprecated or Removed: minor; Fixed or Security only: patch),
# moves the entries under `## [X.Y.Z] - <date>` (bin/changelog.py cut), commits `chore(release): vX.Y.Z`, pushes,
# waits for CI on that commit, tags it `vX.Y.Z` (annotated), pushes the tag and runs `gh release create` with the
# section as notes. The version lives in the tag and CHANGELOG.md alone: no version file.
#
# It refuses (exit 1, every reason listed) on: a branch other than the default, a dirty tree (untracked files too), a
# branch behind, ahead of or diverged from origin, CI on HEAD red, cancelled, still running or absent, an empty
# Unreleased section, a tag that exists already, and whatever the repo's `wf_release_check` hook (.claude/issue-workflow.sh) refuses.
# A runner-less cancel (a job GitHub dropped from the queue without a runner, lib.sh WF_RUNNERLESS_JQ, in a run that
# concluded failure, #207) is named as
# such: the HEAD check refuses with the rerun command; the wait for the release commit's CI reruns the run once while it
# is on attempt 1 (`gh run rerun <run> --failed`) and fails naming the command when it is dropped again.
# A release that stopped half-way (CI red or cancelled on the release commit, a failed push) resumes on the next run:
# when HEAD is the untagged `chore(release): vX.Y.Z` commit of the newest CHANGELOG version, it tags it and releases;
# when that tag is not on the remote or has no GitHub release, it pushes it and creates that. Commits after an untagged
# release commit: it refuses and points to docs/releasing.md ("Finishing by hand").
#
#   --dry-run   print the checks, the version and the notes; change nothing (exit 1 when a check refuses)
#   --bump/--version  override the proposed version
#   --date      the release date (default: today)
#   --no-ci     skip the CI checks on HEAD and on the release commit (a repo without CI)
# Env: RELEASE_REMOTE (origin), RELEASE_POLL (seconds between CI polls, 20), RELEASE_CI_TIMEOUT (seconds, 1800),
# RELEASE_CI_GRACE (seconds the release commit may show no CI run, 300).
# Exit: 0 released (or a dry run that would), 1 refused or a step failed, 64 usage.
set -u
DIR=$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
# shellcheck source=lib.sh
. "$DIR/lib.sh"

dry=0 bump="" version="" date="" ci=1
usage() { sed -n '2,30p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-64}"; }
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) dry=1 ;;
    --bump) [ $# -ge 2 ] || usage; bump=$2; shift
      case "$bump" in major | minor | patch) ;; *) echo "release.sh: --bump takes major, minor or patch" >&2; exit 64 ;; esac ;;
    --version) [ $# -ge 2 ] || usage; version=${2#v}; shift
      [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "release.sh: --version takes X.Y.Z" >&2; exit 64; } ;;
    --date) [ $# -ge 2 ] || usage; date=$2; shift
      [[ "$date" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || { echo "release.sh: --date takes YYYY-MM-DD" >&2; exit 64; } ;;
    --no-ci) ci=0 ;;
    -h | --help) usage 0 ;;
    *) echo "release.sh: unknown argument: $1" >&2; exit 64 ;;
  esac
  shift
done
[ -z "$bump" ] || [ -z "$version" ] || { echo "release.sh: --bump and --version exclude each other" >&2; exit 64; }
[ -n "$date" ] || date=$(date +%Y-%m-%d)
remote=${RELEASE_REMOTE:-origin} poll=${RELEASE_POLL:-20} ci_timeout=${RELEASE_CI_TIMEOUT:-1800} ci_grace=${RELEASE_CI_GRACE:-300}

for t in git gh jq python3; do command -v "$t" >/dev/null 2>&1 || { echo "release.sh: $t is missing" >&2; exit 1; }; done
wf_root
cd "$ROOT" || exit 1
CL=CHANGELOG.md
[ -f "$CL" ] || { echo "release.sh: no $CL in $ROOT" >&2; exit 1; }
wf_load

refusals=""
refuse() { refusals="$refusals$1"$'\n'; }
cl() { python3 -I "$DIR/changelog.py" "$@"; }

ci_state() { # ci_state <sha>: green | red <runs> | cancelled <runs> | runnerless <id>:<attempt>[,…] <runs> | running | none | unreadable
  local out base bad id att concl name jobs ids="" txt="" nb=0 nr=0
  out=$(gh api "repos/{owner}/{repo}/actions/runs?head_sha=$1&per_page=100" 2>/dev/null) &&
    jq -e '.workflow_runs | type == "array"' >/dev/null 2>&1 <<<"$out" || { echo unreadable; return; }
  # runs on the default branch only (a pull request run on the same sha does not count); the newest per workflow
  # and event counts: a new run that passed after a cancelled or failed one wins, a schedule run hides no push run
  local sel='[.workflow_runs | map(select((.head_branch // $b) == $b))
      | group_by([.workflow_id // .name, .event // ""])[] | max_by(.created_at // "")] as $r'
  local badf='[$r[] | select((.conclusion // "") as $c | ["success", "skipped", "neutral"] | index($c) | not)] as $bad'
  base=$(jq -r --arg b "$default" "$sel"'
    | if ($r | length) == 0 then "none"
      elif any($r[]; .status != "completed") then "running"
      else '"$badf"'
        | if ($bad | length) == 0 then "green"
          else (if all($bad[]; .conclusion == "cancelled") then "cancelled " else "red " end)
            + ([$bad[] | "\(.name): \(.conclusion)" + (if .id then " (run \(.id))" else "" end)] | join(", ")) end end' <<<"$out")
  case "$base" in red* | cancelled*) ;; *) echo "$base"; return ;; esac
  # a failed run whose failing jobs (its latest attempt) are all runner-less cancels (#207, lib.sh WF_RUNNERLESS_JQ):
  # GitHub dropped them from the queue, no test failed. Every bad run must prove it; anything unread stays red/cancelled.
  # The run must conclude failure: a run cancelled by a newer push (concurrency group) or by hand is `cancelled`, and
  # rerunning it would cancel the newer push's CI.
  bad=$(jq -r --arg b "$default" "$sel | $badf"' | $bad[] | [(.id // ""), (.run_attempt // ""), (.conclusion // ""), (.name // "")] | @tsv' <<<"$out")
  while IFS=$'\t' read -r id att concl name; do
    [ -n "$id$att$concl$name" ] || continue
    nb=$((nb + 1))
    case "$id:$att" in *[!0-9:]* | :* | *:) break ;; esac
    [ "$concl" = failure ] || break
    jobs=$(gh api "repos/{owner}/{repo}/actions/runs/$id/jobs?per_page=100" 2>/dev/null) || break
    jq -e "$WF_RUNNERLESS_JQ"' .jobs | type == "array"
      and ([.[] | select((.conclusion // "") as $c | ["success", "skipped", "neutral"] | index($c) | not)]
        | length > 0 and all(.[]; runnerless))' >/dev/null 2>&1 <<<"$jobs" || break
    nr=$((nr + 1)); ids="$ids${ids:+,}$id:$att"
    txt="$txt${txt:+, }$name: cancelled without a runner (run $id, attempt $att)"
  done <<<"$bad"
  if [ "$nb" -gt 0 ] && [ "$nr" = "$nb" ]; then echo "runnerless $ids $txt"; else echo "$base"; fi
}
rerun_cmds() { # rerun_cmds <id>:<attempt>[,…]: "gh run rerun <id> --failed" per run, joined with "; "
  printf '%s\n' "$1" | tr ',' '\n' | sed 's/:.*//; s/^/gh run rerun /; s/$/ --failed/' | paste -sd ';' - | sed 's/;/; /g'
}

# gh picks its own repo (an `upstream` remote wins): point it at the remote this script pushes to
slug=$(wf_url_slug "$(git remote get-url "$remote" 2>/dev/null)")
[ -z "$slug" ] || export GH_REPO=$slug

# --- where we are
branch=$(git branch --show-current)
default=$(git symbolic-ref --short "refs/remotes/$remote/HEAD" 2>/dev/null) && default=${default#"$remote"/}
[ -n "$default" ] || default=$(gh repo view --json defaultBranchRef -q .defaultBranchRef.name 2>/dev/null)
[ -n "$default" ] || default=main
[ "$branch" = "$default" ] || refuse "on branch '${branch:-detached HEAD}', not the default branch '$default'"
[ -z "$(git status --porcelain)" ] || refuse "the working tree is not clean (git status --short)"
if git fetch -q --tags "$remote" "$default" 2>/dev/null; then
  head=$(git rev-parse HEAD) up=$(git rev-parse "$remote/$default" 2>/dev/null)
  if [ "$head" != "$up" ]; then
    if git merge-base --is-ancestor HEAD "$remote/$default" 2>/dev/null; then refuse "behind $remote/$default: git pull --ff-only"
    elif git merge-base --is-ancestor "$remote/$default" HEAD 2>/dev/null; then refuse "ahead of $remote/$default: unpushed commits"
    else refuse "diverged from $remote/$default"; fi
  fi
else
  refuse "cannot fetch $remote/$default"
fi
head=$(git rev-parse HEAD)

# --- what to do: cut a new version, or resume one that stopped half-way
latest=$(cl latest "$CL") || exit 1
has_tag() { git rev-parse -q --verify "refs/tags/v$1" >/dev/null; }
mode=cut reason=""
bump_line=$(cl bump "$CL"); rc=$?
[ "$rc" = 0 ] || [ "$rc" = 3 ] || exit 1
rel_sha=""
[ -z "$latest" ] || has_tag "$latest" ||
  rel_sha=$(git log --format='%H%x09%s' | awk -F'\t' -v s="chore(release): v$latest" '$2 == s { print $1; exit }')
release_state() { # release_state <tag>: present (a draft too) | missing | unreadable (a gh error is not a missing release)
  local out
  gh api "repos/{owner}/{repo}" --jq .id >/dev/null 2>&1 || { echo unreadable; return; }
  if out=$(gh release view "$1" --json tagName 2>&1); then echo present
  elif grep -qi 'release not found' <<<"$out"; then echo missing
  else echo unreadable; fi
}
if [ -n "$rel_sha" ] && [ "$rel_sha" = "$head" ]; then
  mode=tag # the release commit is HEAD, untagged: finish that release first
elif [ -n "$rel_sha" ]; then
  mode=blocked
  refuse "v$latest's release commit ${rel_sha:0:7} has no tag and commits came after it: finish it by hand (docs/releasing.md, \"Finishing by hand\")"
elif [ -n "$latest" ] && has_tag "$latest" &&
  [ "$(git log -1 --format=%s "v$latest^{commit}" 2>/dev/null)" = "chore(release): v$latest" ]; then
  # a tag of ours (on its release commit): its GitHub release must exist before a new cut
  case "$(release_state "v$latest")" in
    missing) mode=release ;;
    unreadable) mode=blocked; refuse "cannot read the GitHub release of v$latest (gh auth status?)" ;;
  esac
fi
[ "$mode" != cut ] || [ "$rc" != 3 ] || refuse "## [Unreleased] in $CL has no entries: nothing to release"
if [ "$mode" = blocked ]; then printf '%s' "$refusals" | sed 's/^/release.sh: refused: /' >&2; exit 1; fi

remote_tag=1
if [ "$mode" != cut ]; then
  git ls-remote --exit-code --tags "$remote" "refs/tags/v$latest" >/dev/null 2>&1 || remote_tag=0
  [ -z "$bump$version" ] || [ "$version" = "$latest" ] ||
    refuse "resuming v$latest: --bump and --version do not apply (the version is in $CL already)"
  version=$latest
elif [ "$rc" = 0 ]; then
  proposed=${bump_line%% *} reason=${bump_line#* }
  if [ -n "$version" ]; then reason="$reason; overridden to v$version"
  elif [ -z "$latest" ]; then version=1.0.0 reason="first release${bump:+; --bump ignored}"
  else
    [ -z "$bump" ] || [ "$bump" = "$proposed" ] || reason="$reason; overridden to $bump"
    [ -n "$bump" ] || bump=$proposed
    IFS=. read -r ma mi pa <<<"$latest"
    case "$bump" in major) version="$((ma + 1)).0.0" ;; minor) version="$ma.$((mi + 1)).0" ;; patch) version="$ma.$mi.$((pa + 1))" ;; esac
  fi
  if [ -n "$latest" ] && { [ "$version" = "$latest" ] || wf_version_lt "$version" "$latest"; }; then
    refuse "v$version is not above the latest version v$latest"
  fi
  ! has_tag "$version" || refuse "tag v$version exists already"
fi

if [ "$ci" = 1 ] && [ "$mode" = cut ]; then
  s=$(ci_state "$head")
  case "$s" in
    green) ;;
    none) refuse "no CI run on HEAD ${head:0:7} (wait for it, or --no-ci for a repo without CI)" ;;
    cancelled*) refuse "CI was cancelled on HEAD ${head:0:7} (${s#cancelled }): rerun the workflow, then release.sh" ;;
    runnerless*) r=${s#runnerless }
      refuse "CI on HEAD ${head:0:7} was dropped by GitHub before a runner took it (${r#* }; a runner-less cancel, not a test failure): $(rerun_cmds "${r%% *}"), then release.sh when it is green" ;;
    running) refuse "CI is still running on HEAD ${head:0:7}: rerun when it is done" ;;
    unreadable) refuse "cannot read the CI runs of HEAD ${head:0:7} (gh auth status?)" ;;
    *) refuse "CI is red on HEAD ${head:0:7}: ${s#red }" ;;
  esac
fi
if [ -n "$version" ] && wf_has wf_release_check; then
  if out=$(wf_release_check "$version" 2>&1); then [ -z "$out" ] || echo "wf_release_check: $out"
  else refuse "wf_release_check: ${out:-refused}"; fi
fi

# --- the plan
if [ -z "$version" ] || { [ "$mode" = cut ] && [ "$rc" = 3 ]; }; then printf '%s' "$refusals" | sed 's/^/release.sh: refused: /' >&2; exit 1; fi
notes=$(mktemp); trap 'rm -f "$notes"' EXIT
if [ "$mode" = cut ]; then cl notes "$CL" >"$notes"; else cl notes "$CL" "$version" >"$notes"; fi
from=""; [ "$mode" != cut ] || from=${latest:+v$latest -> }
echo "release.sh: ${from}v$version ($mode${reason:+: $reason}) on $default at ${head:0:7}"
case "$mode" in
  cut) echo "  steps: $CL Unreleased -> [$version] - $date; commit 'chore(release): v$version'; push; wait for CI; tag v$version; push the tag; gh release create" ;;
  tag) echo "  steps (resume): $([ "$ci" = 0 ] || echo "wait for CI on ${rel_sha:0:7}; ")tag v$version; push the tag; gh release create" ;;
  release) echo "  steps (resume): $([ "$remote_tag" = 1 ] || echo "push the tag v$version; ")gh release create v$version" ;;
esac
echo "  notes:"; sed 's/^/    /' "$notes"
if [ -n "$refusals" ]; then
  printf '%s' "$refusals" | sed 's/^/release.sh: refused: /' >&2
  exit 1
fi
[ "$dry" = 0 ] || { echo "release.sh: dry run, nothing changed"; exit 0; }

# --- do it
fail() { echo "release.sh: $1" >&2; exit 1; }
if [ "$mode" = cut ]; then
  cl cut "$CL" "$version" "$date" || fail "could not rewrite $CL"
  if ! git commit -q -m "chore(release): v$version" -- "$CL"; then
    git checkout -q -- "$CL" || fail "commit failed, and restoring $CL failed: git checkout -- $CL"
    left=$(git status --porcelain)
    fail "commit failed: $CL restored${left:+; still changed (by a commit hook?): $(printf '%s' "$left" | tr '\n' ' ')}"
  fi
  git push -q "$remote" "HEAD:$default" || fail "push failed: the release commit is local; fix, push it, rerun release.sh (it resumes)"
  rel_sha=$(git rev-parse HEAD)
  echo "release.sh: pushed ${rel_sha:0:7}"
fi
if [ "$mode" != release ]; then
  if [ "$ci" = 1 ]; then
    waited=0 reran=""
    while :; do
      s=$(ci_state "$rel_sha")
      case "$s" in
        green) break ;;
        runnerless*) # rerun once (#207): only runs on attempt 1 that this call has not rerun yet; attempt 2+ fails
          r=${s#runnerless } again=""
          for ra in $(printf '%s' "${r%% *}" | tr ',' ' '); do
            [ "${ra#*:}" = 1 ] || again=1
          done
          [ -z "$again" ] || fail "CI on ${rel_sha:0:7} was dropped by GitHub before a runner took it again (${r#* }; a runner-less cancel, not a test failure): no tag created. Re-run it ($(rerun_cmds "${r%% *}")), then release.sh: it resumes while HEAD is still ${rel_sha:0:7}"
          for ra in $(printf '%s' "${r%% *}" | tr ',' ' '); do
            case " $reran " in *" ${ra%%:*} "*) continue ;; esac # the runs API still shows the attempt this call reran
            err=$(gh run rerun "${ra%%:*}" --failed 2>&1) ||
              fail "CI on ${rel_sha:0:7} was dropped by GitHub before a runner took it (${r#* }) and its rerun was refused ($(printf '%s' "$err" | head -c 200 | tr '\n' ' ')): no tag created. Re-run it (gh run rerun ${ra%%:*} --failed), then release.sh: it resumes while HEAD is still ${rel_sha:0:7}"
            reran="$reran ${ra%%:*}"
            echo "release.sh: run ${ra%%:*} on ${rel_sha:0:7} got no runner (runner-less cancel): rerun started"
          done ;;
        cancelled*) fail "CI was cancelled on ${rel_sha:0:7} (${s#cancelled }; a newer push to $default cancels it): no tag created. Re-run it (gh run rerun <run>), then release.sh: it resumes while HEAD is still ${rel_sha:0:7} (after a newer push: docs/releasing.md, \"Finishing by hand\")" ;;
        red*) fail "CI is red on ${rel_sha:0:7} (${s#red }): no tag created. A flake: re-run it (gh run rerun <run>), then release.sh. A real failure: fix it on $default and finish by hand (docs/releasing.md, \"Finishing by hand\")" ;;
        unreadable) fail "cannot read the CI runs of ${rel_sha:0:7} (gh auth status?): no tag created. Rerun release.sh: it resumes" ;;
        none) [ "$waited" -lt "$ci_grace" ] ||
          fail "no CI run on ${rel_sha:0:7} after ${ci_grace}s (a workflow that skips CHANGELOG-only commits?): rerun release.sh --no-ci" ;;
      esac
      case "$s" in runnerless*) r=${s#runnerless }; s="rerun of a runner-less cancel: ${r#* }" ;; esac
      [ "$waited" -lt "$ci_timeout" ] || fail "CI on ${rel_sha:0:7} not green after ${ci_timeout}s ($s): rerun release.sh to resume"
      sleep "$poll"; waited=$((waited + poll))
      [ "$poll" -gt 0 ] || waited=$((waited + 1))
    done
    echo "release.sh: CI green on ${rel_sha:0:7}"
  fi
  git tag -a "v$version" -m "v$version" "$rel_sha" || fail "tag failed"
  echo "release.sh: tagged v$version"
fi
# a tag that is local only (its push failed before) goes up first
if ! git ls-remote --exit-code --tags "$remote" "refs/tags/v$version" >/dev/null 2>&1; then
  git push -q "$remote" "refs/tags/v$version" || fail "pushing the tag failed: rerun release.sh (it pushes the tag and creates the release)"
fi
gh release create "v$version" --verify-tag --title "v$version" --notes-file "$notes" >/dev/null ||
  fail "gh release create failed: rerun release.sh (it creates the missing release)"
url=$(gh release view "v$version" --json url -q .url 2>/dev/null)
echo "release.sh: released v$version${url:+ $url}"
