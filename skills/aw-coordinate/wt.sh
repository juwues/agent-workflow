#!/usr/bin/env bash
# Put a stage's branch into the worktree a subagent runs in (aw-coordinate subagent mode, subagent-mode.md).
# The harness gives every stage subagent a fresh, isolated worktree (`isolation: worktree`) on a branch of its own
# naming; this is the subagent's first command.
#
#   wt.sh init <branch> [--dir <worktree path>]
#
# Run inside the subagent's worktree (--dir <path>: from there, for a Bash tool whose cwd was reset to the main checkout). Where the branch comes from, in this order:
#   - it is checked out here already: nothing to do
#   - another worktree holds it (an earlier stage of the issue): that worktree is removed and the branch taken over,
#     only when it is clean and everything on the branch is on origin; else exit 3 and nothing is changed
#     (a Claude Code lock on it, reason `claude …`, is dropped first: the harness may keep it past the agent; another lock stays: exit 3)
#   - a local branch, or only origin/<branch>: switched to (fast-forwarded to origin/<branch> when behind)
#   - nowhere: created from the fetched default branch (origin/HEAD, else origin/main)
# The branch the harness made is deleted when it has no commits of its own.
# Then the project's one-time worktree setup (wf_setup, else wf_install; lib.sh wf_setup_worktree, the marker prep reads
# too), since the harness installs nothing: `setup: <hook> (ran | already done | failed: <its last line>)`; a tracked file
# the setup rewrote goes back to HEAD's version (`setup: restored …`), so the next stage can take the worktree over. A failed setup
# does not change the exit code (the branch is in place; the next wt.sh or merge-pr.sh prep tries again).
# Refuses (exit 1, nothing changed): the main checkout, a worktree with uncommitted or untracked changes, a failed fetch.
# Prints `worktree: <path>` and `branch: <branch> (<where it came from>)`.
# Exit: 0 ok, 1 refused, 3 the branch's other worktree has uncommitted or unpushed work, 64 usage.
set -uo pipefail
die() { echo "wt.sh: $*" >&2; exit "${2:-1}"; }
[ "${1:-}" = init ] && [ -n "${2:-}" ] && { [ $# = 2 ] || { [ $# = 4 ] && [ "$3" = --dir ] && [ -n "$4" ]; }; } || { sed -n '2,6p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64; }
b=$2
[ $# = 2 ] || cd "$4" 2>/dev/null || { echo "wt.sh: --dir $4: no such directory" >&2; exit 64; }
DIR=$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd -P) # physical: ../../bin through the skill link (#131)
git check-ref-format --branch "$b" >/dev/null 2>&1 || die "not a branch name: $b" 64

setup() { # the project's one-time worktree setup, after the branch is in place
  local hook log src pre made p
  # shellcheck source=../../bin/lib.sh
  . "$DIR/../../bin/lib.sh" 2>/dev/null && wf_load || { echo "setup: skipped (lib.sh not found next to wt.sh)"; return 0; }
  hook=$(wf_setup_hook); [ -n "$hook" ] || return 0
  pre=$(git diff --name-only --no-renames HEAD | LC_ALL=C sort)
  log=$(mktemp); wf_setup_worktree "$top" >"$log" 2>&1; src=$?
  case $src in
    0) echo "setup: $hook (ran)" ;;
    2) echo "setup: $hook (already done)" ;;
    *) echo "setup: $hook (failed: $(grep . "$log" | tail -1 | cut -c1-300))" ;;
  esac
  rm -f "$log"
  # a tracked file the setup rewrote (npm install and its lockfile) would make the next stage's takeover refuse this
  # worktree and the base merge refuse the file: back to HEAD's version; the worker's own changes stay
  made=$(git diff --name-only --no-renames HEAD | LC_ALL=C sort | LC_ALL=C comm -13 <(printf '%s\n' "$pre") -)
  if [ -n "$made" ]; then
    while IFS= read -r p; do git checkout -q HEAD -- "$p"; done <<<"$made"
    echo "setup: restored $(printf '%s\n' "$made" | paste -sd, - | sed 's/,/, /g') (the setup changed it; the worktree stays clean for the next stage)"
  fi
}

top=$(git rev-parse --show-toplevel 2>/dev/null) || die "not in a git repository"
rp() { (cd "$1" 2>/dev/null && pwd -P) || printf '%s\n' "$1"; }
gd=$(rp "$(git rev-parse --git-dir)"); cd_=$(rp "$(git rev-parse --git-common-dir)")
[ "$gd" != "$cd_" ] || die "refusing: $top is the main checkout, not a worktree of its own (start the subagent with isolation: worktree)"
cd "$top" || die "cd $top failed"
old=$(git branch --show-current)
if [ "$old" = "$b" ]; then echo "worktree: $top"; echo "branch: $b (already here)"; setup; exit 0; fi
[ -z "$(git status --porcelain)" ] || die "refusing: $top has uncommitted or untracked changes"
git fetch -q --prune origin 2>/dev/null || die "git fetch origin failed: nothing changed"

def=$(git symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null); def=${def#origin/}
[ -n "$def" ] || def=main
has() { git show-ref --verify --quiet "$1"; }

# the worktree that holds <branch>, if any
other=$(git worktree list --porcelain | awk -v want="branch refs/heads/$b" '/^worktree /{w = substr($0, 10)} $0 == want {print w; exit}')
if [ -n "$other" ]; then
  main=$(git worktree list --porcelain | awk '/^worktree /{print substr($0, 10); exit}')
  [ "$(rp "$other")" != "$(rp "$main")" ] || die "refusing: $b is checked out in the main checkout ($main)"
  [ -z "$(git -C "$other" status --porcelain 2>/dev/null)" ] || die "busy: $other ($b) has uncommitted or untracked changes: nothing changed" 3
  has "refs/remotes/origin/$b" || die "busy: $b in $other was never pushed: nothing changed" 3
  [ "$(git rev-list --count "origin/$b..$b")" = 0 ] || die "busy: $b in $other has commits that are not on origin: nothing changed" 3
  if ! git worktree remove "$other" >/dev/null 2>&1; then
    # Claude Code locks the worktree of every agent it starts and may keep the lock past the agent's end (worktrees.md,
    # "Worktree locks"): the earlier stage is over, so that lock goes; a lock somebody else set (other reason, none) stays
    lock=$(git worktree list --porcelain | awk -v w="$other" '/^worktree /{c = (substr($0, 10) == w)} c && /^locked/{print; exit}')
    case "$lock" in
      "locked claude"*)
        git worktree unlock "$other" >/dev/null 2>&1 && git worktree remove "$other" >/dev/null 2>&1 ||
          die "busy: git worktree remove $other failed after unlocking its Claude Code lock ($lock): nothing changed" 3 ;;
      locked*) die "busy: $other is locked (${lock#locked }): not a Claude Code lock, so it stays; nothing changed" 3 ;;
      *) die "busy: git worktree remove $other failed: nothing changed" 3 ;;
    esac
  fi
  from="taken over from $other"
fi

if has "refs/heads/$b"; then
  git switch -q "$b" || die "git switch $b failed"
  from=${from:-local branch}
elif has "refs/remotes/origin/$b"; then
  git switch -q -c "$b" --track "origin/$b" || die "git switch -c $b origin/$b failed"
  from="from origin/$b"
else
  has "refs/remotes/origin/$def" || die "no origin/$def to start $b from"
  git switch -q -c "$b" --no-track "origin/$def" || die "git switch -c $b origin/$def failed"
  from="new from origin/$def"
fi
if has "refs/remotes/origin/$b" && [ "$(git rev-list --count "origin/$b..HEAD")" = 0 ]; then
  git merge -q --ff-only "origin/$b" 2>/dev/null || true # behind origin: catch up; ahead or diverged: left as it is
fi
# the harness's own branch: gone when it carries nothing (its tip is on the default branch)
if [ -n "$old" ] && [ "$old" != "$def" ] && git merge-base --is-ancestor "$old" "origin/$def" 2>/dev/null; then
  git branch -q -D "$old" 2>/dev/null || true
fi
echo "worktree: $top"
echo "branch: $b ($from)"
setup
