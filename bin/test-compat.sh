#!/usr/bin/env bash
# Tests for compat/: the skill rename map (compat/renames) names every skill of this checkout, the old script paths
# removed after v1.0.0 stay gone, and no old skill name is left in the text outside compat/. Run: bash bin/test-compat.sh
set -u
DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "$DIR/.." && pwd -P)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export WF_GLOBAL_SETTINGS="$T/no-global-settings.sh" # never the real ~/.claude settings
export WF_PROTO_DIR="$T/proto-serve" # never the real prototype-server registry
fail=0; n=0
eq() { n=$((n + 1)); [ "$2" = "$3" ] || { fail=$((fail + 1)); echo "FAIL [$1] want '$3' got '$2'"; }; }
check() { n=$((n + 1)); if eval "$2"; then :; else fail=$((fail + 1)); echo "FAIL [$1]"; fi; }

R="$ROOT/compat/renames"
COORD=aw-coordinate
OLDS=$(awk -v s="$COORD" '$2 == s { print $1 }' "$R") # every name the coordinator skill had
eq "the rename map names both old names of the coordinator skill" "$(echo $OLDS | wc -w | tr -d ' ')" 2
eq "compat/ holds only the map and its README (the old script paths are gone)" "$(ls "$ROOT/compat" | tr '\n' ' ')" "README.md renames "
check "no SKILL.md anywhere under compat/ (no skill under an old name)" '[ -z "$(find "$ROOT/compat" -name SKILL.md)" ]'

# the rename map names every skill of this checkout, and no old name is a skill
eq "every skill folder is a new name in the map" "$(ls "$ROOT/skills" | sort | tr '\n' ' ')" "$(grep -v '^#' "$R" | awk 'NF { print $2 }' | sort -u | tr '\n' ' ')"
eq "no old name is listed twice" "$(grep -v '^#' "$R" | awk 'NF { print $1 }' | sort | uniq -d)" ""
check "no old name is a skill folder" '! grep -v "^#" "$R" | awk "NF { print \$1 }" | while read -r o; do [ -e "$ROOT/skills/$o" ] && echo hit; done | grep -q hit'

# old-name check: no old skill name of the map is left in the text of this checkout. Outside compat/ (the map) only
# history may name a skill as it was called then: the files matching OLD_NAME_OK (basename globs).
OLD_NAME_OK="CHANGELOG* retro-log.md retro-archive.md retro-size.md"
old_name_hits() { # old_name_hits <root>: `<file>:<line>:<text>` of every old skill name in the TRACKED files of <root> (git grep), compat/ left out
  local root=$1 o x
  set --
  for o in $(grep -v '^#' "$R" | awk 'NF { print $1 }'); do set -- "$@" -e "$o"; done
  set -- "$@" -- . ':(exclude)compat'
  for x in $OLD_NAME_OK; do set -- "$@" ":(exclude,glob)**/$x"; done
  git -C "$root" grep -nIF "$@" || true
}
F="$T/oldnames"; mkdir -p "$F/skills/x" "$F/compat/any" "$F/.claude" "$F/docs" "$F/node_modules/p"; git -C "$F" init -q
echo "run /$COORD" >"$F/skills/x/SKILL.md"
for o in $OLDS; do echo "$o" >>"$F/compat/any/README.md"; echo "then /$o ran" >>"$F/.claude/retro-log.md"; echo "$o" >>"$F/CHANGELOG.md"; done
git -C "$F" add -A
eq "old-name check: compat/ and history files may name an old skill" "$(old_name_hits "$F")" ""
for o in $OLDS; do
  mkdir -p "$F/docs" "$F/.claude"; echo "see /$o section 5" >"$F/docs/a.md"; git -C "$F" add docs/a.md
  eq "old-name check: $o in a doc is reported" "$(old_name_hits "$F")" "docs/a.md:1:see /$o section 5"
  git -C "$F" rm -qf docs/a.md; echo "~/.claude/skills/$o/next.sh" >"$F/.claude/profile.md"; git -C "$F" add .claude/profile.md
  eq "old-name check: $o in a dot folder is reported" "$(old_name_hits "$F" | cut -d: -f1,2)" ".claude/profile.md:1"
  git -C "$F" rm -qf .claude/profile.md
done
# only tracked files count: untracked or ignored content (.claude/worktrees/, node_modules/, scratch files) never fails the check
echo "node_modules/" >"$F/.gitignore"; git -C "$F" add .gitignore
for o in $OLDS; do echo "/$o" >"$F/scratch.md"; echo "$o" >"$F/node_modules/p/x.md"; done
eq "old-name check: untracked and gitignored files naming an old skill are not reported" "$(old_name_hits "$F")" ""
rm "$F/scratch.md"
hits=$(old_name_hits "$ROOT"); n=$((n + 1))
if [ -n "$hits" ]; then
  fail=$((fail + 1)); echo "FAIL [no old skill name outside compat/]"; printf '%s\n' "$hits" | cut -c1-200 | sed 's/^/  /'
  echo "  Use the new name (compat/renames: <old> <new>). Only compat/ and history files ($OLD_NAME_OK) keep an old one."
fi

echo "compat: $((n - fail))/$n passed"
[ $fail = 0 ]
