#!/usr/bin/env bash
# The coordinator's registration: how a board client (Tandem) finds the chat to send a Push to (docs/contract.md
# "Push and launch", contract v2).
#
#   register.sh write <run_id>    after run-create, and after run-use when a Run is resumed
#   register.sh remove <run_id>   when the Run ends
#   register.sh prune             remove the registrations of killed coordinators (write does it too)
#
# write: in an Orca chat (ORCA_STRUCTURED_SESSION=1 and ORCA_AGENT_SESSION_ID set) writes
# ${WF_RUNS_DIR:-~/.claude/aw-runs}/<run_id>.json = {"run", "repo", "orca_session_id", "written"} atomically, and
# removes the other registrations of the same chat (run-create and run-use bind one Run to a chat). Outside an Orca
# chat (a terminal, subagent mode) it writes nothing: a client cannot push to such a coordinator. WF_RUNS_DIR is read
# from the environment only, as a client reads it. The repo: WF_REPO, else the checkout's remotes, else gh.
# remove: deletes the file when this chat wrote it, or when it names no chat (unreadable); a Run resumed in another
# chat owns it then: kept.
# prune: removes each registration whose chat is gone (killed, closed, or its session lost): `orca agent list` does not
# list it, `orca agent show` answers agent_unknown or shows it in no place (Orca keeps a closed chat readable, so `agent
# read` proves nothing; a chat asleep mid-turn is not listed but still has a place), and its `written` is more than 7
# days old; one `pruned: <file> (…)` line each. It asks this machine's Orca (`--environment local`).
# Only when the list can be trusted: orca answers ok with a complete agents list of this machine that, in an Orca chat,
# names this chat; else nothing goes and it says `prune skipped: <reason>`. Files that do not parse, or lack a chat id
# or a parsable `written`, stay. write prunes after writing; its exit does not depend on the prune.
# Exit: 0 done; 1 no repo, a malformed session id, a failed write, a skipped or failed prune (prune only); 64 usage.
set -uo pipefail
DIR=$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
# shellcheck source=../../bin/lib.sh
. "$DIR/../../bin/lib.sh"
usage() { sed -n '2,23p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64; }

STALE_DAYS=7
dir=${WF_RUNS_DIR:-$HOME/.claude/aw-runs}
sid=${ORCA_AGENT_SESSION_ID:-}

# prune [<file to keep>]: see the header. Prints a line per removed file; 1 when skipped or a removal failed.
prune() {
  local keep=${1:-} list ids f rec owner written old verdict aside failed=0
  [ -d "$dir" ] || return 0
  list=$(orca agent list --environment local --json 2>/dev/null) || { echo "prune skipped: orca agent list failed" >&2; return 1; }
  # complete: ok, an agents array, not truncated, and this machine's host in scope (ORCA_ENVIRONMENT can point elsewhere)
  ids=$(jq -r 'if .ok == true and (.result.agents | type) == "array" and (.result.truncated // false) == false
      and ((.result.hostScope.hostIds // ["local"]) | index("local"))
    then .result.agents[] | .orcaSessionId // empty else error("incomplete") end' <<<"$list" 2>/dev/null) ||
    { echo "prune skipped: orca agent list gave no complete chat list" >&2; return 1; }
  if [ -n "$sid" ] && ! grep -qxF -- "$sid" <<<"$ids"; then
    echo "prune skipped: orca agent list does not list this chat ($sid)" >&2; return 1
  fi
  for f in "$dir"/*.json; do
    [ -f "$f" ] && [ "$f" != "$keep" ] || continue
    rec=$(jq -r --argjson days "$STALE_DAYS" 'objects | select((.orca_session_id | type) == "string" and .orca_session_id != "")
      | [.orca_session_id, (.written | tostring), (try ((.written | fromdateiso8601) < (now - $days * 86400)) catch false)]
      | @tsv' "$f" 2>/dev/null) || continue
    IFS=$'\t' read -r owner written old <<<"$rec"
    [ "$old" = true ] || continue
    case "$owner" in *[!A-Za-z0-9-]* | -*) continue ;; esac # not an id Orca prints: never asked about
    grep -qxF -- "$owner" <<<"$ids" && continue
    # not listed is no proof (a chat asleep mid-turn is not listed, yet open): gone only when Orca does not know the chat
    # (agent_unknown) or shows it in no place (closed). The real CLI exits 1 on agent_unknown, so only the JSON counts.
    verdict=$(orca agent show --id "$owner" --environment local --json 2>/dev/null |
      jq -r 'if .ok == true then (if (.result.places | type) == "array" then (if (.result.places | length) == 0 then "closed" else "open" end) else empty end)
        elif .ok == false then (.error.code // "error") else empty end' 2>/dev/null)
    case "$verdict" in
      agent_unknown | closed) ;;
      '') echo "register.sh: kept $f: orca agent show gave no verdict on chat $owner" >&2; failed=1; continue ;;
      *) continue ;; # open, or another error: no proof
    esac
    # another chat may resume the Run and rewrite the file meanwhile: move it aside (atomic), check it is still what was
    # judged, and put a newer registration back unless an even newer one took the name
    aside="$dir/.prune.$$.${f##*/}"
    if ! mv "$f" "$aside" 2>/dev/null; then
      [ -e "$f" ] && { echo "register.sh: cannot remove $f" >&2; failed=1; }
      continue # gone already: another prune took it
    fi
    if [ "$(jq -r '[.orca_session_id, (.written | tostring)] | @tsv' "$aside" 2>/dev/null)" = "$owner"$'\t'"$written" ]; then
      rm -f "$aside"; echo "pruned: $f (chat $owner gone from Orca, written $written)"
    else
      ln "$aside" "$f" 2>/dev/null; rm -f "$aside"
    fi
  done
  return "$failed"
}

[ $# -ge 1 ] || usage
cmd=$1
if [ "$cmd" = prune ]; then
  [ $# -eq 1 ] || usage
  prune; exit $?
fi
[ $# -eq 2 ] || usage
run=$2
case "$cmd" in write | remove) ;; *) usage ;; esac
case "$run" in '' | *[!A-Za-z0-9_-]*) echo "register.sh: run id must be letters, digits, _ or -: $run" >&2; exit 64 ;; esac
file="$dir/$run.json"

if [ "$cmd" = remove ]; then
  if [ ! -e "$file" ]; then echo "none: $file"; exit 0; fi
  owner=$(jq -r 'objects | .orca_session_id // empty' "$file" 2>/dev/null) || owner=""
  if [ -n "$owner" ] && [ "$owner" != "$sid" ]; then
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
# a chat is bound to one Run: its older registrations go, whatever repo (unreadable or foreign files stay)
for f in "$dir"/*.json; do
  [ -f "$f" ] && [ "$f" != "$file" ] || continue
  other=$(jq -r 'objects | .orca_session_id // empty' "$f" 2>/dev/null) || continue
  [ "$other" = "$sid" ] && rm -f "$f"
done
echo "registered: $file"
prune "$file" || : # a killed coordinator's registration goes; a skipped prune keeps everything and said why
exit 0
