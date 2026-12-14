#!/usr/bin/env bash
# Checks a retro runs on the instruction files it edits, so that the sum of many small fixes stays visible and bounded.
#
#   retro-check.sh delta <base-ref> [FILE...]   bytes per instruction file, base-ref -> working tree, and the net sum;
#                                               exit 1 when a file over its cap grew (default FILE: every changed .md
#                                               except retro logs and CHANGELOG.md)
#   retro-check.sh caps FILE...                 files over their cap; exit 1 when any
#   retro-check.sh residue FILE...              incident history left in a rule (cost notes such as "25 min lost",
#                                               "8 min, #469"); exit 1 when any
#
# Caps (fixed, bytes): CLAUDE.md and the profile (.claude/issue-workflow.md) 15360 (the global "Budget" and the profile
# budget), SKILL.md 12288, any other .md 8192.
# A file over its cap may not grow; the deep retro shrinks it.
set -uo pipefail

die() { echo "retro-check.sh: $*" >&2; exit 64; }

cap() {
  case "$(basename "$1")" in
    CLAUDE.md | issue-workflow.md) echo 15360 ;;
    SKILL.md) echo 12288 ;;
    *) echo 8192 ;;
  esac
}

size() { if [ -f "$1" ]; then wc -c <"$1" | tr -d ' '; else echo 0; fi; }

cmd=${1:-}; shift || true
case "$cmd" in
  delta)
    base=${1:-}; [ -n "$base" ] || die 'usage: delta <base-ref> [FILE...]'; shift
    git rev-parse --verify -q "$base^{commit}" >/dev/null || die "unknown ref: $base"
    top=$(git rev-parse --show-toplevel) || die 'not in a git work tree'
    cd "$top" || exit 1
    if [ $# -eq 0 ]; then
      files=$({ git diff --name-only "$base" -- '*.md'; git ls-files --others --exclude-standard -- '*.md'; } |
        grep -v -E '(^|/)(retro-(log|size|archive)[^/]*|CHANGELOG)\.md$' | sort -u)
    else
      files=$(printf '%s\n' "$@")
    fi
    add=0; del=0; bad=0
    while IFS= read -r f; do
      [ -n "$f" ] || continue
      b=$(git cat-file -p "$base:$f" 2>/dev/null | wc -c | tr -d ' ')
      a=$(size "$f"); d=$((a - b)); c=$(cap "$f"); note=""
      [ "$d" -gt 0 ] && add=$((add + d)) || del=$((del - d))
      if [ "$d" -gt 0 ] && [ "$a" -gt "$c" ]; then note="  OVER CAP $c and grew"; bad=1; fi
      printf '%+7d  %7d  %s%s\n' "$d" "$a" "$f" "$note"
    done <<<"$files"
    echo "net $((add - del)) bytes (+$add -$del)"
    exit $bad
    ;;
  caps)
    [ $# -gt 0 ] || die 'usage: caps FILE...'
    bad=0
    for f in "$@"; do
      a=$(size "$f"); c=$(cap "$f")
      if [ "$a" -gt "$c" ]; then echo "$a > $c  $f"; bad=1; fi
    done
    exit $bad
    ;;
  residue)
    [ $# -gt 0 ] || die 'usage: residue FILE...'
    # A cost or provenance note: minutes lost, or minutes next to an issue, PR or run id. A plain duration
    # ("2-3 min", "waits up to 5 min") is a fact and passes.
    re='[0-9]+ ?min(utes)? lost|lost (~|about )?[0-9]+ ?min|cost [^.;]{0,40}[0-9]+ ?min|[0-9]+ ?min(utes)?[,;] ?(#|kd#|PR|run)|(#|kd#)[0-9]{2,}[^.;()]{0,30}[,:]? ~?[0-9]+ ?min'
    grep -n -o -E ".{0,40}($re).{0,20}" "$@" /dev/null && exit 1
    exit 0
    ;;
  *) sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'; [ -z "$cmd" ] || exit 64 ;;
esac
