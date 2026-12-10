#!/usr/bin/env bash
# The coordinator's registration: how a board client (Tandem) finds the chat to send a Push to (docs/contract.md
# "Push and launch", contract v2).
#
#   register.sh write <run_id>    after run-create, and after run-use when a Run is resumed
#   register.sh remove <run_id>   when the Run ends
#
# write: in an Orca chat (ORCA_STRUCTURED_SESSION=1 and ORCA_AGENT_SESSION_ID set) writes
# ${WF_RUNS_DIR:-~/.claude/aw-runs}/<run_id>.json = {"run", "repo", "orca_session_id", "written"} atomically, and
# removes the older registrations of the same chat for the same repo. Outside an Orca chat (a terminal, subagent mode)
# it writes nothing: a client cannot push to such a coordinator. WF_RUNS_DIR is read from the environment only, as a
# client reads it. The repo: WF_REPO, else the checkout's remotes, else gh.
# remove: deletes the file only when this chat wrote it (a Run resumed in another chat owns it then: kept).
# Exit: 0 written, removed, none, kept or not registered; 1 no repo, a malformed session id or a failed write; 64 usage.
set -uo pipefail
DIR=$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
# shellcheck source=../../bin/lib.sh
. "$DIR/../../bin/lib.sh"
usage() { sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64; }

[ $# -eq 2 ] || usage
cmd=$1; run=$2
case "$cmd" in write | remove) ;; *) usage ;; esac
case "$run" in '' | *[!A-Za-z0-9_-]*) echo "register.sh: run id must be letters, digits, _ or -: $run" >&2; exit 64 ;; esac
dir=${WF_RUNS_DIR:-$HOME/.claude/aw-runs}
file="$dir/$run.json"

sid=${ORCA_AGENT_SESSION_ID:-}
if [ "$cmd" = remove ]; then
  if [ ! -e "$file" ]; then echo "none: $file"; exit 0; fi
  owner=$(jq -r 'objects | .orca_session_id // empty' "$file" 2>/dev/null) || owner=""
  if [ -z "$sid" ] || [ "$owner" != "$sid" ]; then
    echo "kept: $file belongs to chat ${owner:-unknown}, not this one (${sid:-no Orca chat})"; exit 0
  fi
  rm -f "$file" || { echo "register.sh: cannot remove $file" >&2; exit 1; }
  echo "removed: $file"
  exit 0
fi

if [ "${ORCA_STRUCTURED_SESSION:-}" != 1 ] || [ -z "$sid" ]; then
  echo "not registered: not an Orca chat (no ORCA_STRUCTURED_SESSION=1 with ORCA_AGENT_SESSION_ID); a client cannot push to this coordinator"
  exit 0
fi
case "$sid" in *[!A-Za-z0-9-]*) echo "register.sh: malformed ORCA_AGENT_SESSION_ID: $sid" >&2; exit 1 ;; esac
repo=$(wf_repo_slug 2>/dev/null) || repo=""
[ -n "$repo" ] || { echo "register.sh: no repo (set WF_REPO or run in a checkout of a GitHub repo); nothing written" >&2; exit 1; }

mkdir -p "$dir" 2>/dev/null || { echo "register.sh: cannot create $dir" >&2; exit 1; }
tmp=$(mktemp "$dir/.register.XXXXXX" 2>/dev/null) || { echo "register.sh: cannot write in $dir" >&2; exit 1; }
if ! jq -n --arg run "$run" --arg repo "$repo" --arg sid "$sid" --arg w "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  '{run: $run, repo: $repo, orca_session_id: $sid, written: $w}' >"$tmp" || ! mv -f "$tmp" "$file"; then
  rm -f "$tmp"; echo "register.sh: cannot write $file" >&2; exit 1
fi
# a new Run of this chat in this repo replaces its older ones there; another repo's Run may still wait on the user
# (unreadable or foreign files stay)
for f in "$dir"/*.json; do
  [ -f "$f" ] && [ "$f" != "$file" ] || continue
  other=$(jq -r 'objects | "\(.orca_session_id // "")\t\(.repo // "")"' "$f" 2>/dev/null) || continue
  [ "$other" = "$sid"$'\t'"$repo" ] && rm -f "$f"
done
echo "registered: $file"
