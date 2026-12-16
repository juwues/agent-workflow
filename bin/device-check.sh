#!/usr/bin/env bash
# Device check (#231): whether a PR needs the device-check helper, and the machine-wide device lock that lets one
# device check run at a time (simulators, emulators and connected devices are one resource per machine).
#
#   device-check.sh due <pr> [-R <owner/repo>]
#        due: <k> file(s): <first 3>   exit 0: a changed file matches the project's WF_DEVICE_GLOBS
#        not due: ...                  exit 1: no changed file matches
#        off: <why>                    exit 1: WF_DEVICE_GLOBS or WF_DEVICE_SKILL is empty (the project has no device check)
#        an unreadable diff            exit 2 (stderr)
#   device-check.sh lock <issue> [--repo <owner/repo>] [--wait <secs>]
#        take the lock for <repo>#<issue> (repo: --repo, else the checkout's). Free, or already ours (the time is
#        refreshed): `locked: <tag>`, exit 0. Another holder younger than WF_DEVICE_LOCK_TTL (default 2h): `busy: <tag>
#        since <m> min`, exit 3; with --wait, poll every DEVICE_POLL s (default 30) until it is free or the time is up.
#        Older than the TTL, or unreadable: taken over, `locked: <tag> (took over a stale lock of <holder>, <m> min old)`.
#   device-check.sh unlock <issue> [--repo <owner/repo>]
#        ours: removed (`unlocked: <tag>`); none held: `unlocked: nothing held`; exit 0. Another's: nothing removed, exit 3.
#   device-check.sh status                free | held: <tag> since <m> min [(stale)]; writes nothing
#
# The lock file: $WF_DEVICE_LOCK, else <claude config dir>/agent-workflow-device.lock (machine-wide, outside every repo),
# one line `<tag> <epoch seconds>`. Every read-modify-write runs under a short guard file created with noclobber (as
# spec.sh's ports lock), so two racing `lock` calls never both win.
# Exit: 0 ok, 1 not due / off, 2 diff unreadable, 3 busy or held by another, 64 usage.
set -uo pipefail
DIR=$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
# shellcheck source=lib.sh
. "$DIR/lib.sh"
die() { echo "device-check.sh: $*" >&2; exit 64; }

cmd=${1:-}
[ -n "$cmd" ] || { sed -n '2,23p' "$0" | sed 's/^# \{0,1\}//'; exit 64; }
shift
wf_load

if [ "$cmd" = due ]; then
  pr=${1:-}; shift || true
  case "$pr" in "" | *[!0-9]*) die "due: <pr> must be a PR number, got '$pr'" ;; esac
  repo=""
  while [ $# -gt 0 ]; do
    case "$1" in -R | --repo) repo=${2:?}; shift 2 ;; *) die "due: unknown flag $1" ;; esac
  done
  [ ${#WF_DEVICE_GLOBS[@]} -gt 0 ] || { echo "off: WF_DEVICE_GLOBS is empty"; exit 1; }
  [ -n "$WF_DEVICE_SKILL" ] || { echo "off: WF_DEVICE_SKILL is empty (the project names no device skill)"; exit 1; }
  files=$(gh pr diff "$pr" --name-only ${repo:+-R "$repo"} 2>/dev/null) || {
    echo "device-check.sh: cannot read the diff of PR #$pr" >&2; exit 2
  }
  hits=""; k=0
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    if wf_match "$f" "${WF_DEVICE_GLOBS[@]}"; then
      k=$((k + 1)); [ $k -gt 3 ] || hits="$hits${hits:+, }$f"
    fi
  done <<<"$files"
  if [ $k -gt 0 ]; then echo "due: $k file(s): $hits$([ $k -le 3 ] || echo ", +$((k - 3))")"; exit 0; fi
  echo "not due: no changed file matches WF_DEVICE_GLOBS"; exit 1
fi

case "$cmd" in lock | unlock | status) ;; *) die "unknown command '$cmd'" ;; esac
LOCK=${WF_DEVICE_LOCK:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/agent-workflow-device.lock}
TTL=$(wf_seconds "$WF_DEVICE_LOCK_TTL") || {
  echo "device-check.sh: WF_DEVICE_LOCK_TTL='$WF_DEVICE_LOCK_TTL' is no duration (2h, 90m, 300s): using 2h" >&2; TTL=7200
}

holder() { # sets HTAG (""= free) and HAGE (seconds; "" = unreadable content, which counts as stale) from the lock file
  local line t
  HTAG=""; HAGE=""
  [ -e "$LOCK" ] || return 0
  line=$(head -1 "$LOCK" 2>/dev/null)
  t=${line##* }
  case "$line" in
    *" "*) case "$t" in "" | *[!0-9]*) ;; *) HTAG=${line% *}; HAGE=$(($(date +%s) - t)); return 0 ;; esac ;;
  esac
  HTAG="${line:-(empty lock file)}"
}
stale() { [ -z "$HAGE" ] || [ "$HAGE" -ge "$TTL" ]; }
mins() { if [ -z "$HAGE" ]; then echo "?"; else echo $((HAGE / 60)); fi; }

if [ "$cmd" = status ]; then
  holder
  if [ -z "$HTAG" ]; then echo free; else echo "held: $HTAG since $(mins) min$(stale && echo " (stale)")"; fi
  exit 0
fi

n=${1:-}; shift || true
case "$n" in "" | *[!0-9]*) die "$cmd: <issue> must be an issue number, got '$n'" ;; esac
repo=""; wait=0
while [ $# -gt 0 ]; do
  case "$1" in
    --repo | -R) repo=${2:?}; shift 2 ;;
    --wait) [ "$cmd" = lock ] || die "unlock: --wait is for lock"
      case "${2:-}" in "" | *[!0-9]*) die "lock: --wait takes whole seconds, got '${2:-}'" ;; esac
      wait=$2; shift 2 ;;
    *) die "$cmd: unknown flag $1" ;;
  esac
done
[ -n "$repo" ] || repo=$(wf_repo_slug 2>/dev/null) || repo=""
TAG="${repo:-local}#$n"
mkdir -p "$(dirname "$LOCK")" || die "cannot create $(dirname "$LOCK")"

GUARD="$LOCK.guard"; HELD=0
trap '[ $HELD = 0 ] || rm -f "$GUARD"' EXIT
create_excl() { local rc; set -C; { echo $$ >"$1"; } 2>/dev/null; rc=$?; set +C; return $rc; } # fails when $1 exists
guard() { # the short read-modify-write guard; a dead holder's guard is removed by one waiter at a time (spec.sh's pattern)
  local i=0 pid
  while ! create_excl "$GUARD"; do
    pid=$(cat "$GUARD" 2>/dev/null)
    if [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null && create_excl "$GUARD.take"; then
      [ "$(cat "$GUARD" 2>/dev/null)" != "$pid" ] || rm -f "$GUARD"
      rm -f "$GUARD.take"; continue
    fi
    i=$((i + 1))
    [ $i -le 100 ] || die "lock guard $GUARD still held after 10 s (a crashed call? remove it when no device-check.sh runs)"
    sleep 0.1
  done
  HELD=1
}
unguard() { rm -f "$GUARD"; HELD=0; }

if [ "$cmd" = unlock ]; then
  guard; holder
  if [ -z "$HTAG" ]; then unguard; echo "unlocked: nothing held"; exit 0; fi
  if [ "$HTAG" != "$TAG" ]; then unguard; echo "device-check.sh: the device lock is held by $HTAG, not $TAG: nothing removed" >&2; exit 3; fi
  rm -f "$LOCK"; unguard; echo "unlocked: $TAG"; exit 0
fi

write_lock() { # under the guard; a lock that cannot be written is no lock
  echo "$TAG $(date +%s)" 2>/dev/null >"$LOCK" || { unguard; echo "device-check.sh: cannot write $LOCK" >&2; exit 2; }
  unguard
}
t0=$SECONDS
while :; do
  guard; holder
  if [ -z "$HTAG" ] || [ "$HTAG" = "$TAG" ]; then
    write_lock; echo "locked: $TAG"; exit 0
  fi
  if stale; then
    old=$HTAG; m=$(mins)
    write_lock; echo "locked: $TAG (took over a stale lock of $old, $m min old)"; exit 0
  fi
  unguard
  if [ $((SECONDS - t0)) -ge "$wait" ]; then echo "busy: $HTAG since $(mins) min"; exit 3; fi
  sleep "${DEVICE_POLL:-30}"
done
