#!/usr/bin/env bash
# Tests for the settings layer: lib.sh wf_load (defaults → global file → repo config, env for the caps) and settings.sh.
# Run: bash bin/test-settings.sh
set -u
DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export WF_GLOBAL_SETTINGS="$T/global.sh"
unset WF_COMMENT_CAP WF_ISSUE_LOG_DIR WF_REPO
R="$T/repo"; mkdir -p "$R/.claude"; git -C "$R" init -q
cd "$R" || exit 1
fail=0; n=0
eq() { n=$((n + 1)); [ "$2" = "$3" ] || { fail=$((fail + 1)); echo "FAIL [$1] want '$3' got '$2'"; }; }
check() { n=$((n + 1)); if eval "$2"; then :; else fail=$((fail + 1)); echo "FAIL [$1]"; fi; }
S="$DIR/settings.sh"
reset() { rm -f "$WF_GLOBAL_SETTINGS" "$R/.claude/issue-workflow.sh"; }

eq "path before the global file exists" "$(bash "$S" path | head -1)" "global: $T/global.sh (absent)"

reset
eq "default strong tier" "$(bash "$S" get WF_MODEL_STRONG)" opus
eq "default heavy tier" "$(bash "$S" get WF_MODEL_HEAVY)" opus
check "show lists the heavy tier" 'bash "$S" show | grep -q "^WF_MODEL_HEAVY=opus *(default)$"'
eq "default digest cap" "$(bash "$S" get WF_DIGEST_CAP)" 2h
check "show marks defaults" 'bash "$S" show | grep -q "^WF_MAX_WORKERS=3 *(default)$"'
check "show lists the machine budget (cap 6, load auto)" 'bash "$S" show | grep -q "^WF_MACHINE_MAX_WORKERS=6 *(default)$" && bash "$S" show | grep -q "^WF_LOAD_MAX=auto *(default)$"'
eq "sprint mode is off by default" "$(bash "$S" get WF_SPRINT)" off
check "show lists the sprint setting" 'bash "$S" show | grep -q "^WF_SPRINT=off *(default)$"'
echo 'WF_SPRINT=on' >"$WF_GLOBAL_SETTINGS"
eq "global sprint mode" "$(bash "$S" get WF_SPRINT)" on
echo 'WF_SPRINT=off' >"$R/.claude/issue-workflow.sh"
eq "a repo turns sprint mode off again" "$(bash "$S" get WF_SPRINT)" off
check "show marks the repo's sprint value" 'bash "$S" show | grep -q "^WF_SPRINT=off *(repo)$"'
reset

printf 'WF_MODEL_DEFAULT=opus\nWF_MODEL_HEAVY=fable\n' >"$WF_GLOBAL_SETTINGS"
eq "global heavy tier" "$(bash "$S" get WF_MODEL_HEAVY)" fable
eq "global over default" "$(bash "$S" get WF_MODEL_DEFAULT)" opus
check "show marks global" 'bash "$S" show | grep -q "^WF_MODEL_DEFAULT=opus *(global)$"'

echo 'WF_MAX_WORKERS=5' >"$WF_GLOBAL_SETTINGS"; echo 'WF_MAX_WORKERS=1' >"$R/.claude/issue-workflow.sh"
eq "repo over global" "$(bash "$S" get WF_MAX_WORKERS)" 1
check "show marks repo" 'bash "$S" show | grep -q "^WF_MAX_WORKERS=1 *(repo)$"'

reset; echo 'WF_COMMENT_CAP=900' >"$WF_GLOBAL_SETTINGS"
eq "global comment cap" "$(bash "$S" get WF_COMMENT_CAP)" 900
eq "env wins for the comment cap" "$(WF_COMMENT_CAP=1200 bash "$S" get WF_COMMENT_CAP)" 1200
check "show marks env" 'WF_COMMENT_CAP=1200 bash "$S" show | grep -q "^WF_COMMENT_CAP=1200 *(env)$"'
reset
eq "env does not win for other settings" "$(WF_MAX_WORKERS=9 bash "$S" get WF_MAX_WORKERS)" 3

mkdir -p "$R/src/a"; touch "$R/src/a/b"
echo 'WF_RISK_GLOBS=(src/**)' >"$WF_GLOBAL_SETTINGS"
check "global globs stay patterns" 'bash "$S" show | grep -qF "WF_RISK_GLOBS=(src/**)"'

echo 'WF_X=(' >"$WF_GLOBAL_SETTINGS"
out=$(bash "$S" get WF_MAX_WORKERS 2>"$T/err"); rc=$?
eq "broken global: exit 0" "$rc" 0
eq "broken global: defaults" "$out" 3
eq "broken global: show labels the values default, not global" "$(bash "$S" show 2>/dev/null | grep -c '(global)')/$(bash "$S" show 2>/dev/null | grep -c '^WF_MAX_WORKERS=3  (default)$')" "0/1"
check "broken global: one stderr line naming the file" '[ "$(wc -l <"$T/err" | tr -d " ")" = 1 ] && grep -qF "$WF_GLOBAL_SETTINGS" "$T/err"'

reset
bash "$S" get WF_NOPE >/dev/null 2>&1; eq "unknown name exits 1" "$?" 1
bash "$S" frob >/dev/null 2>&1; eq "usage exits 64" "$?" 64
check "usage prints the whole header (ends with the show/exit-64 line)" 'bash "$S" frob 2>&1 | grep -q "Exit 64: usage"'

# wf_seconds: the digest cap as seconds
. "$DIR/lib.sh"
eq "2h" "$(wf_seconds 2h)" 7200
eq "90m" "$(wf_seconds 90m)" 5400
eq "plain seconds" "$(wf_seconds 300)" 300
wf_seconds soon >/dev/null 2>&1; eq "junk fails" "$?" 1
eq "300s" "$(wf_seconds 300s)" 300
eq "a leading zero is decimal" "$(wf_seconds 08m)" 480
out=$(wf_seconds 1h30m 2>&1); eq "two units fail without a bash error" "$?/$out" "1/"
eq "decide.sh falls back to 2h on such a cap, quietly" "$(cap=$(wf_seconds 1h30m 2>&1) || cap=7200; echo "$cap")" 7200

# supported versions: plain lines in lib.sh, the tested Orca read from the review snapshot, min never above tested
eq "ORCA_TESTED is the snapshot version" "$ORCA_TESTED" "$(cat "$DIR/../skills/aw-orca-review/snapshot/version")"
check "ORCA_MIN is at most ORCA_TESTED" '[ -n "$ORCA_MIN" ] && ! wf_version_lt "$ORCA_TESTED" "$ORCA_MIN"'
check "GH_MIN is a version" '[[ $GH_MIN =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]'
vlt() { if wf_version_lt "$1" "$2"; then echo lt; else echo ge; fi; }
eq "version compare" "$(vlt 1.4.268 1.4.269) $(vlt 1.4.269 1.4.269) $(vlt 1.4.270 1.4.269) $(vlt 1.9.9 1.10.0) $(vlt 2.0 1.99.99) $(vlt 1.4 1.4.1)" "lt ge ge lt ge lt"
mkdir -p "$T/vbin"; printf '#!/bin/sh\necho "tool version 3.21.4 (2026-01-01)"\n' >"$T/vbin/vtool"; chmod +x "$T/vbin/vtool"
eq "tool version: the first dotted number" "$(PATH="$T/vbin:$PATH" wf_tool_version vtool)" 3.21.4
eq "tool version: a missing tool prints nothing" "$(wf_tool_version no-such-tool-xyz)" ""
eq "the installed revision is a setting" "$(bash "$S" show 2>/dev/null | grep -c '^WF_INSTALLED_REV=')" 1

# decide.sh takes the comment cap from the global file
echo 'WF_COMMENT_CAP=10' >"$WF_GLOBAL_SETTINGS"
printf 'eleven char' >"$T/c.md"
bash "$DIR/decide.sh" check "$T/c.md" >/dev/null 2>&1; eq "decide.sh cap from global" "$?" 65

# decide.sh runs with set -e: a settings file whose command returns non-zero, or that does not parse, must not kill it
printf 'command -v no-such-tool-xyz >/dev/null && WF_PM=pnpm\n' >"$WF_GLOBAL_SETTINGS"
printf 'short' >"$T/ok.md"
bash "$DIR/decide.sh" check "$T/ok.md" >/dev/null 2>&1; eq "decide.sh survives a false last line" "$?" 0
printf 'WF_X=(\n' >"$WF_GLOBAL_SETTINGS"
bash "$DIR/decide.sh" check "$T/ok.md" >/dev/null 2>"$T/err2"; eq "decide.sh survives an unparsable global file" "$?" 0
check "unparsable global file: stderr names it" 'grep -qF "$WF_GLOBAL_SETTINGS" "$T/err2"'
rm -f "$WF_GLOBAL_SETTINGS"


# settings.sh profile: template version and size budget
. "$DIR/lib.sh"
TPL="$DIR/../reference/project-profile.md"
want=$(sed -n 's/.*<!-- profile-template: \([0-9][0-9]*\) -->.*/\1/p' "$TPL" | head -1)
check "template carries a version line" '[ -n "$want" ]'
P="$T/profile.md"
printf '# p\n\n<!-- profile-template: %s -->\n\n## Labels\n\n- a\n' "$want" >"$P"
eq "current profile is silent" "$(bash "$S" profile "$P")" ""
printf '# p\n\n## Labels\n\n- a\n' >"$P"
eq "no version: one line" "$(bash "$S" profile "$P")" "profile older than the template (none < $want): run /aw-setup update"
printf '# p\n\n<!-- profile-template: 0 -->\n\n## Labels\n' >"$P"
check "older version: one line" '[ "$(bash "$S" profile "$P" | wc -l | tr -d " ")" = 1 ] && bash "$S" profile "$P" | grep -q "^profile older than the template (0 < "'
printf '# p\n\n<!-- profile-template: %s -->\n\n## Big\n\n' "$want" >"$P"
head -c 16000 /dev/zero | tr '\0' x >>"$P"; printf '\n\n## Small\n\n- a\n' >>"$P"
out=$(bash "$S" profile "$P")
check "over 15 KB: warns with budget" 'echo "$out" | grep -q "over the 15 KB budget"'
check "over 15 KB: section sizes" 'echo "$out" | grep -q "Big 16"'
check "over 15 KB: convention named" 'echo "$out" | grep -qF "Full text: .claude/issue-workflow/<slug>.md"'
head -c 5000 /dev/zero | tr '\0' x >>"$P"
check "over 20 KB: split now" 'bash "$S" profile "$P" | grep -q "over the 20 KB limit"'
eq "missing profile is silent" "$(bash "$S" profile "$T/none.md")" ""
# pointers and partials
mkdir -p "$R/.claude/issue-workflow"
printf '# p\n\n<!-- profile-template: %s -->\n\n## Big\n\nFull text: .claude/issue-workflow/big.md (read when: build)\n' "$want" >"$P"
out=$(bash "$S" profile "$P")
check "pointer without partial: named" 'echo "$out" | grep -qF "pointer without its partial: .claude/issue-workflow/big.md"'
printf 'x\n' >"$R/.claude/issue-workflow/big.md"
eq "pointer with partial: silent" "$(bash "$S" profile "$P")" ""
printf 'x\n' >"$R/.claude/issue-workflow/old.md"
out=$(bash "$S" profile "$P")
check "partial without pointer: named" 'echo "$out" | grep -qF "partial no pointer names: .claude/issue-workflow/old.md"'
check "partial without pointer: only that one" '[ "$(echo "$out" | wc -l | tr -d " ")" = 1 ]'
printf '# p\n\n<!-- profile-template: %s -->\n\n## Big\n\nFull text: .claude/issue-workflow/old.md\n\nconvention `Full text: .claude/issue-workflow/<slug>.md (read when: x)`\n' "$want" >"$P"
rm -f "$R/.claude/issue-workflow/big.md"
eq "pointer without suffix, quoted convention: silent" "$(bash "$S" profile "$P")" ""
rm -rf "$R/.claude/issue-workflow"
# #137: a UI profile names the non-optional UI sections it lacks; a non-UI profile stays silent; gh note for UI profiles only
mkdir -p "$T/ghold" "$T/ghnew"
printf '#!/bin/sh\necho "gh version 2.50.0 (2026-01-01)"\n' >"$T/ghold/gh"; printf '#!/bin/sh\necho "gh version 2.200.0 (2026-01-01)"\n' >"$T/ghnew/gh"; chmod +x "$T/ghold/gh" "$T/ghnew/gh"
GH_MIN=$(sed -n 's/^GH_MIN=//p' "$DIR/lib.sh")
printf '# p\n\n<!-- profile-template: %s -->\n\n## Labels\n\n- a\n' "$want" >"$P"
eq "non-UI profile (no UI section, detect says no): silent, also with an old gh" "$(PATH="$T/ghold:$PATH" bash "$S" profile "$P")" ""
printf '# p\n\n<!-- profile-template: %s -->\n\n## Labels\n\n- a\n\n## Design quality\n<!-- ui -->\n\n- brief: x\n\n## Screenshots\n<!-- ui -->\n\n- tool: y\n' "$want" >"$P"
out=$(PATH="$T/ghnew:$PATH" bash "$S" profile "$P")
check "UI profile missing Components and Prototype: one line naming them" '[ "$(printf "%s\n" "$out" | wc -l | tr -d " ")" = 1 ] && printf "%s" "$out" | grep -q "^UI profile without the section(s) Components, Prototype: .*run /aw-setup update"'
check "optional UI sections (Copy, Pattern check, Design feedback, Canvas) are not reported" '! printf "%s" "$out" | grep -q -e Copy -e "Pattern check" -e Canvas -e "Design feedback"'
out=$(PATH="$T/ghold:$PATH" bash "$S" profile "$P")
check "UI profile with an old gh: the gh note too, naming both versions" 'printf "%s\n" "$out" | grep -q "^gh 2.50.0 is older than $GH_MIN: .*--attach"'
printf '# p\n\n<!-- profile-template: %s -->\n\n## Design quality\n<!-- ui -->\n\n## Components\n<!-- ui -->\n\n## Screenshots\n<!-- ui -->\n\n## Prototype\n\nFull text: .claude/issue-workflow/proto.md (read when: design)\n' "$want" >"$P"
mkdir -p "$R/.claude/issue-workflow"; : >"$R/.claude/issue-workflow/proto.md"
eq "UI profile with every non-optional section (a pointer section counts): silent with a new gh" "$(PATH="$T/ghnew:$PATH" bash "$S" profile "$P")" ""
rm -rf "$R/.claude/issue-workflow"
printf '# p\n\n<!-- profile-template: %s -->\n\n## Labels\n\n- a\n' "$want" >"$P"
printf '{"dependencies":{"react":"1"}}\n' >"$R/package.json"
check "detect says ui: yes and the profile has no UI section: reported" 'bash "$S" profile "$P" | grep -q "^UI profile without the section(s) Design quality, Components, Screenshots, Prototype"'
rm -f "$R/package.json"
# wf_gh_note: older, equal, newer, missing
gn() { PATH="$1:$PATH" bash -c ". \"$DIR/lib.sh\"; wf_gh_note"; }
check "wf_gh_note: older names both versions" 'gn "$T/ghold" | grep -q "^gh 2.50.0 is older than $GH_MIN:"'
eq "wf_gh_note: newer is silent" "$(gn "$T/ghnew")" ""
mkdir -p "$T/ghmin"; printf '#!/bin/sh\necho "gh version %s"\n' "$GH_MIN" >"$T/ghmin/gh"; chmod +x "$T/ghmin/gh"
eq "wf_gh_note: equal to GH_MIN is silent" "$(gn "$T/ghmin")" ""
eq "wf_gh_note: no gh is silent" "$(PATH="/usr/bin:/bin" bash -c ". \"$DIR/lib.sh\"; command -v gh >/dev/null && exit 0; wf_gh_note")" ""
# show ends with the check for the repo's own profile
printf '# p\n\n## Labels\n' >"$R/.claude/issue-workflow.md"
check "show prints the version line" 'bash "$S" show | grep -q "^profile older than the template"'
rm -f "$R/.claude/issue-workflow.md"
echo "$((n - fail))/$n passed"
[ "$fail" = 0 ]
