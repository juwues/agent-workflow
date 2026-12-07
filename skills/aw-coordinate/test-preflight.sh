#!/usr/bin/env bash
# Tests for preflight.sh: without `orca` (a PATH without it; nothing is uninstalled) /aw-coordinate goes on in subagent mode.
# Run: bash skills/aw-coordinate/test-preflight.sh
set -u
DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
BASH_BIN=$(command -v bash)
mkdir -p "$T/empty" "$T/orca"
ln -s "$(command -v cat)" "$T/empty/cat"; ln -s "$(command -v cat)" "$T/orca/cat" # the only command the script runs
printf '#!/bin/sh\nexit 0\n' >"$T/orca/orca"; chmod +x "$T/orca/orca"

fail=0; n=0
eq() { n=$((n + 1)); [ "$2" = "$3" ] || { fail=$((fail + 1)); echo "FAIL [$1] want '$3' got '$2'"; }; }
has() { n=$((n + 1)); printf '%s\n' "$out" | grep -qF -- "$2" || { fail=$((fail + 1)); echo "FAIL [$1] no '$2' in the message"; }; }

out=$(PATH="$T/empty" "$BASH_BIN" "$DIR/preflight.sh" 2>"$T/err"); code=$?
eq "without orca on PATH: exit 69" "$code" 69
eq "without orca: nothing on stderr (the message is the output)" "$(cat "$T/err")" ""
has "says what is missing" 'No `orca` on PATH'
has "names the mode it goes on in" "subagent mode"
has "names the file the skill continues with" "subagent-mode.md"
eq "without orca: one line (it is passed on to the user)" "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" 1
n=$((n + 1)); [ -f "$DIR/subagent-mode.md" ] || { fail=$((fail + 1)); echo "FAIL [subagent-mode.md exists]"; }

export ORCA_TERMINAL_HANDLE=term_test # the tests below run as an Orca terminal; the one outside is tested last

# asked for by the user: the same mode with Orca installed
out=$(PATH="$T/orca" "$BASH_BIN" "$DIR/preflight.sh" --subagents 2>"$T/err"); code=$?
eq "--subagents with orca on PATH: exit 69" "$code" 69
has "--subagents: names the mode" "Asked for subagent mode"
out=$(PATH="$T/orca" "$BASH_BIN" "$DIR/preflight.sh" --bogus 2>/dev/null); code=$?
eq "unknown argument: exit 64, nothing on stdout" "$code/$out" "64/"

out=$(PATH="$T/orca" "$BASH_BIN" "$DIR/preflight.sh" 2>&1); code=$?
eq "with orca on PATH: exit 0, no output" "$code/$out" "0/"

# an Orca older than ORCA_MIN (bin/lib.sh): one warning line naming both versions, still exit 0; at the minimum: nothing
MIN=$(. "$DIR/../../bin/lib.sh"; echo "$ORCA_MIN")
printf '#!/bin/sh\necho 1.4.100\n' >"$T/orca/orca"
out=$(PATH="$T/orca" "$BASH_BIN" "$DIR/preflight.sh" 2>"$T/err"); code=$?
eq "old Orca: exit 0 (a warning never blocks)" "$code" 0
has "old Orca: warning names the installed and the minimum version" "Warning: Orca 1.4.100 is older than the supported minimum $MIN"
eq "old Orca: one line, nothing on stderr" "$(printf '%s\n' "$out" | wc -l | tr -d ' ')/$(cat "$T/err")" "1/"
# run by bare name (cd + `bash preflight.sh`): the warning must still appear
printf '#!/bin/sh\necho 1.4.100\n' >"$T/orca/orca"
out=$(cd "$DIR" && PATH="$T/orca" "$BASH_BIN" preflight.sh 2>&1); code=$?
has "bare name: the warning still appears" "Warning: Orca 1.4.100 is older"
printf '#!/bin/sh\necho %s\n' "$MIN" >"$T/orca/orca"
out=$(PATH="$T/orca" "$BASH_BIN" "$DIR/preflight.sh" 2>&1); code=$?
eq "Orca at the minimum: exit 0, no output" "$code/$out" "0/"

# #137: gh older than GH_MIN warns in both modes; the session repo (--repo) is checked, subagent mode names it
GH_MIN=$(. "$DIR/../../bin/lib.sh"; echo "$GH_MIN")
mkdir -p "$T/old" "$T/repo"
for t in cat git tr; do ln -sf "$(command -v $t)" "$T/old/$t"; done
printf '#!/bin/sh\n[ "$1" = --version ] && echo "gh version 2.50.0"\n' >"$T/old/gh"; chmod +x "$T/old/gh"
out=$(PATH="$T/old" "$BASH_BIN" "$DIR/preflight.sh" 2>&1); code=$?
eq "no orca, old gh: exit 69" "$code" 69
has "no orca, old gh: warning names both versions" "Warning: gh 2.50.0 is older than $GH_MIN"
cp "$T/orca/orca" "$T/old/orca"; printf '#!/bin/sh\necho %s\n' "$(. "$DIR/../../bin/lib.sh"; echo "$ORCA_MIN")" >"$T/old/orca"
out=$(PATH="$T/old" "$BASH_BIN" "$DIR/preflight.sh" 2>&1); code=$?
eq "orca, old gh: exit 0, one warning line" "$code/$(printf '%s\n' "$out" | wc -l | tr -d ' ')" "0/1"
has "orca, old gh: the warning" "Warning: gh 2.50.0 is older than $GH_MIN"
# a checkout whose origin is owner/repo
git init -q "$T/repo"; git -C "$T/repo" remote add origin https://github.com/Acme/widgets.git
out=$(cd "$T/repo" && PATH="$T/old" "$BASH_BIN" "$DIR/preflight.sh" --repo acme/WIDGETS 2>&1); code=$?
eq "--repo equal to the session repo (case-insensitive): goes on" "$code" 0
out=$(cd "$T/repo" && PATH="$T/old" "$BASH_BIN" "$DIR/preflight.sh" --repo acme/other 2>&1); code=$?
eq "--repo another repo: exit 70" "$code" 70
has "--repo mismatch: names both repos" "This session is in Acme/widgets but the input names acme/other"
eq "--repo mismatch: one line" "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" 1
out=$(cd "$T/repo" && PATH="$T/old" "$BASH_BIN" "$DIR/preflight.sh" --repo acme/other --subagents 2>&1); code=$?
eq "--repo mismatch also with --subagents: exit 70" "$code" 70
out=$(cd "$T" && PATH="$T/old" "$BASH_BIN" "$DIR/preflight.sh" --repo acme/other 2>&1); code=$?
eq "session repo unreadable (not a checkout): --repo never fails" "$code" 0
out=$(PATH="$T/old" "$BASH_BIN" "$DIR/preflight.sh" --repo 2>&1); code=$?
eq "--repo without a value: exit 64" "$code" 64
out=$(cd "$T/repo" && PATH="$T/old" "$BASH_BIN" "$DIR/preflight.sh" --subagents 2>/dev/null); code=$?
eq "--subagents: exit 69" "$code" 69
has "subagents: names the session repo" "Session repo: Acme/widgets (the subagents' worktrees, issues and PRs"
has "subagents: no profile yet" "No .claude/issue-workflow.md in Acme/widgets: /aw-setup creates the profile"
mkdir -p "$T/repo/.claude"; : >"$T/repo/.claude/issue-workflow.md"
out=$(cd "$T/repo" && PATH="$T/old" "$BASH_BIN" "$DIR/preflight.sh" --subagents 2>/dev/null)
eq "subagents with a profile: two lines (mode, session repo)" "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" 2

# the skill runs it first, before the Orca guide it cannot load without the CLI
first=$(awk '/^## 0\. Preflight/ {p = 1; next} p && /^1\. / {print; exit}' "$DIR/SKILL.md")
n=$((n + 1)); case "$first" in *"exit 69"*subagent-mode.md*) ;; *) fail=$((fail + 1)); echo "FAIL [SKILL.md step 1 sends exit 69 to subagent-mode.md]" ;; esac
n=$((n + 1)); case "$first" in *preflight.sh*) ;; *) fail=$((fail + 1)); echo "FAIL [SKILL.md preflight step 1 runs preflight.sh] got '$(printf '%s' "$first" | cut -c1-80)'" ;; esac

# orca on PATH but not an Orca terminal: subagent mode, one line
out=$(env -u ORCA_TERMINAL_HANDLE -u ORCA_CLI_COMMAND PATH="$T/orca" "$BASH_BIN" "$DIR/preflight.sh" 2>"$T/err"); code=$?
eq "orca on PATH, not an Orca terminal: exit 69" "$code" 69
has "not an Orca terminal: says so" "this session is not an Orca terminal"
has "not an Orca terminal: names the mode" "subagent mode"
eq "not an Orca terminal: one line, nothing on stderr" "$(printf '%s\n' "$out" | wc -l | tr -d ' ')/$(cat "$T/err")" "1/"

echo "preflight: $((n - fail))/$n passed"
[ $fail = 0 ]
