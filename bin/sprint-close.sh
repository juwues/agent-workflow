#!/usr/bin/env bash
# Safety net for sprint trackers (reference/sprint.md): close an open tracker whose sprint is over but whose closing
# PR did not name it (the hardening PR closed the members, `merge-pr.sh after` closes only what the PR body names).
#
#   sprint-close.sh [--dry-run]     called by sweep.sh (and by hand); --dry-run prints `would close`, changes nothing
#
# A tracker is an open issue with label `sprint` whose body starts with `<!-- sprint-tracker -->`. It is closed only when
# every fact is proven; any unproven fact keeps it, with one line `kept tracker #<t>: <reason>`:
#   - the body has a table row `| #<n> <title> | <state> | <PRs> |` (at least one member) and at least one member
#     whose state (trimmed, backticks stripped) is not exactly `dropped` (all dropped: kept, the sprint may not have started);
#   - every member that is not `dropped` is CLOSED (an unparseable state counts as not dropped); a dropped member stays
#     open by design and is ignored;
#   - the body names `Integration branch: \`<ib>\``, and no open PR has <ib> as base or head, or names a member or the
#     tracker in its body (`#<n>`, word-bounded);
#   - `origin/<ib>` is absent, or fully contained in origin's default branch (after a fetch): a branch that still holds
#     commits the default branch lacks is unhardened work (a member closed by hand between rounds). The branch merely
#     existing is no reason: a hardening PR from a branch off <ib> leaves <ib> on origin, contained in the default branch.
#     The default branch comes from origin/HEAD, else the remote's HEAD; any git failure keeps the tracker.
# A row's state is compared whole (`dropped (reverted)` is not `dropped`). An open decision request does not keep a finished
# tracker: the close drops `needs-decision` and the note says why.
# Action: `decide.sh note` (why), `gh issue close --reason completed`, drop `needs-decision`, delete the coordination log.
# Any gh failure keeps the tracker (and says why). Exit: 0 (also when trackers were kept), 1 when the tracker list
# could not be read, 64 usage. Bash 3.2.
set -uo pipefail
DIR=$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
# shellcheck source=lib.sh
. "$DIR/lib.sh"
dry=0
case "${1:-}" in
  "") ;;
  --dry-run) dry=1 ;;
  *) echo "usage: sprint-close.sh [--dry-run]" >&2; exit 64 ;;
esac
[ $# -le 1 ] || { echo "usage: sprint-close.sh [--dry-run]" >&2; exit 64; }

export GIT_TERMINAL_PROMPT=0 # an origin that wants credentials fails (the tracker is kept) instead of waiting for a prompt
PRLIMIT=200
trackers=$(gh issue list --label sprint --state open --json number,body --limit 100 2>/dev/null) || {
  echo "sprint-close: cannot list the open sprint trackers (gh issue list failed): nothing closed"; exit 1; }
nums=$(jq -r '.[] | select(.body // "" | test("^\\s*<!-- sprint-tracker -->")) | .number' <<<"$trackers" 2>/dev/null) || {
  echo "sprint-close: unreadable tracker list: nothing closed"; exit 1; }
[ -n "$nums" ] || exit 0

prs=""; prs_state=unread # the open PRs, read once and only when a tracker gets that far
kept() { echo "kept tracker #$1: $2"; }

for t in $nums; do
  body=$(jq -r --argjson t "$t" '.[] | select(.number == $t) | .body' <<<"$trackers" | tr -d '\r')
  rows=$(printf '%s\n' "$body" | wf_sprint_rows)
  if [ -z "$rows" ]; then kept "$t" "no member row parses"; continue; fi
  members=$(printf '%s\n' "$rows" | awk -F'\t' '{print $1}' | sort -u)
  live=$(printf '%s\n' "$rows" | awk -F'\t' '$2 != "dropped" {print $1}' | sort -u)
  if [ -z "$live" ]; then kept "$t" "every member is dropped"; continue; fi
  ib=$(printf '%s\n' "$body" | sed -n 's/^Integration branch: `\([^`]*\)`.*$/\1/p' | head -1)
  if [ -z "$ib" ]; then kept "$t" "no 'Integration branch: \`<branch>\`' line in the body"; continue; fi

  why=""
  for m in $live; do
    st=$(gh issue view "$m" --json state -q .state 2>/dev/null) || { why="cannot read member #$m (gh issue view failed)"; break; }
    [ "$st" = CLOSED ] || { why="member #$m is ${st:-in an unknown state}, not CLOSED"; break; }
  done
  if [ -n "$why" ]; then kept "$t" "$why"; continue; fi

  if [ "$prs_state" = unread ]; then
    if prs=$(gh pr list --state open --json number,baseRefName,headRefName,body --limit $PRLIMIT 2>/dev/null) &&
      [ "$(jq 'length' <<<"$prs" 2>/dev/null)" -lt $PRLIMIT ] 2>/dev/null; then prs_state=ok
    else prs_state=bad; fi
  fi
  if [ "$prs_state" = bad ]; then kept "$t" "cannot list the open PRs completely (gh pr list failed or hit its limit)"; continue; fi
  ids=$(printf '%s\n%s\n' "$members" "$t" | sort -u | jq -Rn '[inputs | select(length > 0)]')
  tied=$(jq -r --arg ib "$ib" --argjson ids "$ids" '
    [.[] | . as $p
      | select($p.baseRefName == $ib or $p.headRefName == $ib
          or any($ids[]; . as $i | ($p.body // "") | test("#" + $i + "([^0-9A-Za-z_]|$)")))
      | "#\($p.number)"] | join(" ")' <<<"$prs") || { kept "$t" "unreadable PR list"; continue; }
  if [ -n "$tied" ]; then kept "$t" "open PR tied to the sprint: $tied"; continue; fi

  # the integration branch must hold nothing the default branch lacks (absent counts as hardened)
  defb=$(git symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null) && defb=${defb#origin/} ||
    defb=$(git ls-remote --symref origin HEAD 2>/dev/null | awk '$1 == "ref:" && $3 == "HEAD" { sub("^refs/heads/", "", $2); print $2; exit }')
  if [ -z "$defb" ]; then kept "$t" "cannot tell origin's default branch (git failed)"; continue; fi
  git ls-remote --exit-code --heads origin "refs/heads/$ib" >/dev/null 2>&1; lr=$?
  if [ $lr = 0 ]; then
    git fetch -q origin "+refs/heads/$ib:refs/remotes/origin/$ib" "+refs/heads/$defb:refs/remotes/origin/$defb" >/dev/null 2>&1 ||
      { kept "$t" "cannot fetch origin/$ib and origin/$defb (git fetch failed)"; continue; }
    git merge-base --is-ancestor "refs/remotes/origin/$ib" "refs/remotes/origin/$defb" >/dev/null 2>&1; an=$?
    if [ $an = 1 ]; then kept "$t" "origin/$ib holds commits origin/$defb lacks (unhardened work)"; continue
    elif [ $an != 0 ]; then kept "$t" "cannot compare origin/$ib with origin/$defb (git failed)"; continue; fi
  elif [ $lr != 2 ]; then kept "$t" "cannot read origin's branches (git ls-remote failed)"; continue; fi

  reason="Every accepted member of this sprint is closed and no open PR belongs to it (integration branch \`$ib\`): closed by the sweep, as the closing PR did not name the tracker."
  if [ $dry = 1 ]; then echo "would close tracker #$t: all members closed, no open sprint PR"; continue; fi
  "$DIR/decide.sh" note "$t" "$reason" >/dev/null || { kept "$t" "decide.sh note failed"; continue; }
  gh issue close "$t" --reason completed >/dev/null 2>&1 || { echo "sprint-close: closing tracker #$t failed (gh issue close); a note was posted"; continue; }
  gh issue edit "$t" --remove-label needs-decision >/dev/null 2>&1 || echo "sprint-close: tracker #$t closed, but its needs-decision label could not be removed"
  "$DIR/decide.sh" log --rm "$t" || echo "sprint-close: coordination log of #$t not removed"
  echo "closed tracker #$t: all members closed, no open sprint PR"
done
exit 0
