#!/usr/bin/env bash
# Checks a retro runs on the instruction files it edits, so that the sum of many small fixes stays visible and bounded.
#
#   retro-check.sh delta <base-ref> [FILE...]   bytes per instruction file, merge base of <base-ref> and HEAD -> working
#                                               tree, and the net sum; exit 1 when a file over its cap grew. Default
#                                               FILE: every changed .md except retro logs, CHANGELOG, READMEs and docs/
#   retro-check.sh caps FILE...                 files over their cap; exit 1 when any
#   retro-check.sh residue FILE...              incident history left in a rule (cost notes such as "25 min lost",
#                                               "(8 min, #469)"); exit 1 when any
#
# Caps (fixed, bytes): CLAUDE.md and the profile (.claude/issue-workflow.md) 20480 (the hard limit of the global
# "Budget" and of the profile), SKILL.md 12288, any other .md 8192. A file over its cap may not grow; the deep retro
# shrinks it.
set -uo pipefail

die() { echo "retro-check.sh: $*" >&2; exit 64; }

cap() {
  case "$(basename "$1")" in
    CLAUDE.md | issue-workflow.md) echo 20480 ;;
    SKILL.md) echo 12288 ;;
    *) echo 8192 ;;
  esac
}

size() { if [ -f "$1" ]; then wc -c <"$1" | tr -d ' '; else echo 0; fi; }
need_files() { for f in "$@"; do [ -f "$f" ] || die "no such file: $f"; done; }

cmd=${1:-}; shift || true
case "$cmd" in
  delta)
    base=${1:-}; [ -n "$base" ] || die 'usage: delta <base-ref> [FILE...]'; shift
    git rev-parse --verify -q "$base^{commit}" >/dev/null || die "unknown ref: $base"
    # against the merge base: commits that reached <base-ref> after this branch started are not this branch's change
    mb=$(git merge-base "$base" HEAD) || die "no merge base of $base and HEAD"
    top=$(git rev-parse --show-toplevel) || die 'not in a git work tree'
    prefix=$(git rev-parse --show-prefix)
    # pairs "<base path><TAB><path>", repo-relative; a rename keeps its old path as the base
    if [ $# -eq 0 ]; then
      pairs=$({ git diff -M --name-status "$mb" -- '*.md' | awk -F'\t' '$1 ~ /^R/ { print $2 "\t" $3; next } { print $2 "\t" $2 }'
        git ls-files --others --exclude-standard --full-name -- "$top" | grep '\.md$' | awk '{ print $0 "\t" $0 }'; } |
        grep -v -E '(^|/)(retro-(log|size|archive)[^/]*|CHANGELOG[^/]*|README[^/]*)\.md$' | grep -v -E '(^|	)docs/' | sort -u)
    else
      pairs=$(for f in "$@"; do
        case "$f" in (/*) d=$(cd "$(dirname "$f")" 2>/dev/null && pwd -P) || d=$(dirname "$f"); r=${d#"$top"/}/$(basename "$f") ;; (*) r=$prefix$f ;; esac
        printf '%s\t%s\n' "$r" "$r"
      done)
    fi
    cd "$top" || exit 1
    add=0; del=0; bad=0
    while IFS=$'\t' read -r old f; do
      [ -n "$f" ] || continue
      b=$(git cat-file -p "$mb:$old" 2>/dev/null | wc -c | tr -d ' ')
      a=$(size "$f"); d=$((a - b)); c=$(cap "$f"); note=""
      if [ "$d" -gt 0 ]; then add=$((add + d)); else del=$((del - d)); fi
      if [ "$d" -gt 0 ] && [ "$a" -gt "$c" ]; then note="  OVER CAP $c and grew"; bad=1; fi
      [ "$old" = "$f" ] || note="$note  (renamed from $old)"
      printf '%+7d  %7d  %s%s\n' "$d" "$a" "$f" "$note"
    done <<<"$pairs"
    echo "net $((add - del)) bytes (+$add -$del)"
    exit $bad
    ;;
  caps)
    [ $# -gt 0 ] || die 'usage: caps FILE...'
    need_files "$@"
    bad=0
    for f in "$@"; do
      a=$(size "$f"); c=$(cap "$f")
      if [ "$a" -gt "$c" ]; then echo "$a > $c  $f"; bad=1; fi
    done
    exit $bad
    ;;
  residue)
    [ $# -gt 0 ] || die 'usage: residue FILE...'
    need_files "$@"
    # A cost note: minutes lost or wasted, a cost in minutes, minutes and an issue/PR id in one parenthesis, or a run id.
    # A plain duration ("waits up to 5 min", "(2-3 min, over the 120 s default)") and an issue named outside a
    # parenthesis with a duration ("per #946 the gate waits 5 min") are rules and pass.
    m='[0-9]+ ?min(utes)?'; id='(#|kd#|PRs? ?#?)[0-9]{2,}'
    re="$m (lost|wasted)|(lost|wasted) (~|about )?$m|cost [^.;()]{0,40}$m|\\([^()]*$m[^()]*$id[^()]*\\)|\\([^()]*$id[^()]*$m[^()]*\\)|$m \\($id|run_[0-9a-f]{8,}"
    grep -n -o -E ".{0,40}($re).{0,20}" "$@" /dev/null && exit 1
    exit 0
    ;;
  *) sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; [ -z "$cmd" ] || exit 64 ;;
esac
