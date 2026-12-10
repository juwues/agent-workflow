#!/usr/bin/env bash
# Tests for register.sh: the coordinator's registration file a board client reads to find its chat (docs/contract.md
# "Push and launch"). No network: WF_REPO names the repo, WF_RUNS_DIR is a temp dir. Run: bash skills/aw-coordinate/test-register.sh
set -u
DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
R="$DIR/register.sh"
T=$(mktemp -d); trap 'chmod -R u+w "$T" 2>/dev/null; rm -rf "$T"' EXIT
export WF_GLOBAL_SETTINGS="$T/no-global-settings.sh" # never the real ~/.claude settings
export WF_RUNS_DIR="$T/runs" WF_REPO=acme/widgets
export ORCA_STRUCTURED_SESSION=1 ORCA_AGENT_SESSION_ID=11111111-2222-3333-4444-555555555555
pass=0; fail=0
eq() { if [ "$2" = "$3" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); printf 'FAIL: %s\n  got:  %s\n  want: %s\n' "$1" "$2" "$3"; fi; }
rc() { "$@" >/dev/null 2>&1; echo $?; }
files() { ls -A "$WF_RUNS_DIR" 2>/dev/null | tr '\n' ' ' | sed 's/ $//'; }
cd "$T" || exit 1

# ---- write in an Orca chat ----
out=$(bash "$R" write run_abc 2>&1); code=$?
eq "write: exit 0, prints the path" "$code/$out" "0/registered: $WF_RUNS_DIR/run_abc.json"
eq "write: the shape a client reads" "$(jq -c '[.run, .repo, .orca_session_id, (.written | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$")), (keys | join(","))]' "$WF_RUNS_DIR/run_abc.json")" \
  '["run_abc","acme/widgets","11111111-2222-3333-4444-555555555555",true,"orca_session_id,repo,run,written"]'
eq "write: only the registration is left (no temp file)" "$(files)" "run_abc.json"
eq "write: the chat id is the session's own env value, nothing looked up" "$(jq -r .orca_session_id "$WF_RUNS_DIR/run_abc.json")" "$ORCA_AGENT_SESSION_ID"

# repeated write: the same single file, a new `written`
mkdir -p "$T/clock"; printf '#!/bin/sh\ncat "%s/clock/now"\n' "$T" >"$T/clock/date"; chmod +x "$T/clock/date"
echo 2026-01-05T09:30:00Z >"$T/clock/now"; PATH="$T/clock:$PATH" bash "$R" write run_abc >/dev/null 2>&1
echo 2026-01-05T10:12:00Z >"$T/clock/now"; PATH="$T/clock:$PATH" bash "$R" write run_abc >/dev/null 2>&1
eq "repeated write: one file, the newer time" "$(files)/$(jq -r .written "$WF_RUNS_DIR/run_abc.json")" "run_abc.json/2026-01-05T10:12:00Z"

# a new Run in the same chat replaces the old registration; another chat's stays
ORCA_AGENT_SESSION_ID=99999999-0000-0000-0000-000000000000 bash "$R" write run_other >/dev/null 2>&1
bash "$R" write run_new >/dev/null 2>&1
eq "a chat holds one registration: run_abc gone, the other chat's kept" "$(files)" "run_new.json run_other.json"

# a chat is bound to one Run: a new Run of the same chat in another repo replaces it too (the chat drops pushes for a
# repo it no longer coordinates)
WF_REPO=acme/gadgets bash "$R" write run_g >/dev/null 2>&1
eq "same chat, other repo: replaced" "$(files)/$(jq -r .repo "$WF_RUNS_DIR/run_g.json")" "run_g.json run_other.json/acme/gadgets"
bash "$R" write run_new >/dev/null 2>&1

# junk in the directory: skipped by the prune, never deleted, the write still succeeds
printf 'not json' >"$WF_RUNS_DIR/junk.json"; printf '{}' >"$WF_RUNS_DIR/locked.json"; chmod 000 "$WF_RUNS_DIR/locked.json"
printf 'x' >"$WF_RUNS_DIR/notes.txt"
out=$(bash "$R" write run_new2 2>&1); code=$?
chmod 644 "$WF_RUNS_DIR/locked.json"
eq "junk and unreadable files: kept, write exit 0" "$code/$(files)" "0/junk.json locked.json notes.txt run_new2.json run_other.json"

# ---- remove ----
out=$(bash "$R" remove run_new2 2>&1); code=$?
eq "remove: exit 0, the file is gone" "$code/$out/$(files)" "0/removed: $WF_RUNS_DIR/run_new2.json/junk.json locked.json notes.txt run_other.json"
# a Run resumed in another chat owns the file: the old chat's remove keeps it
ORCA_AGENT_SESSION_ID=77777777-0000-0000-0000-000000000000 bash "$R" write run_new2 >/dev/null 2>&1
out=$(bash "$R" write run_new2 >/dev/null 2>&1; ORCA_AGENT_SESSION_ID=77777777-0000-0000-0000-000000000000 bash "$R" remove run_new2 2>&1); code=$?
eq "remove by a chat that no longer owns the file: exit 0, kept" "$code/$(printf '%s' "$out" | grep -c '^kept: ')/$(jq -r .orca_session_id "$WF_RUNS_DIR/run_new2.json")" "0/1/$ORCA_AGENT_SESSION_ID"
# an unreadable registration names no chat: remove deletes it
printf '{"run": "run_bad"' >"$WF_RUNS_DIR/run_bad.json"
out=$(bash "$R" remove run_bad 2>&1); code=$?
eq "remove of an unparsable registration: exit 0, removed" "$code/$(printf '%s' "$out" | grep -c '^removed: ')/$([ -e "$WF_RUNS_DIR/run_bad.json" ] && echo there)" "0/1/"
out=$(env -u ORCA_AGENT_SESSION_ID bash "$R" remove run_new2 2>&1); code=$?
eq "remove outside a chat: exit 0, kept" "$code/$(printf '%s' "$out" | grep -c '^kept: ')/$([ -e "$WF_RUNS_DIR/run_new2.json" ] && echo there)" "0/1/there"
bash "$R" remove run_new2 >/dev/null 2>&1
out=$(bash "$R" remove run_new2 2>&1); code=$?
eq "remove of a missing registration: exit 0, none" "$code/$out" "0/none: $WF_RUNS_DIR/run_new2.json"
out=$(WF_RUNS_DIR="$T/never" bash "$R" remove run_x 2>&1); code=$?
eq "remove with no directory: exit 0, none, nothing created" "$code/$([ -e "$T/never" ] && echo made || echo absent)" "0/absent"

# ---- misuse: usage (64), nothing written ----
rm -rf "$WF_RUNS_DIR"
eq "no arguments: 64" "$(rc bash "$R")" 64
eq "write without run id: 64" "$(rc bash "$R" write)" 64
eq "extra argument: 64" "$(rc bash "$R" write run_a run_b)" 64
eq "unknown command: 64" "$(rc bash "$R" show run_a)" 64
eq "usage ends with the Exit line" "$(bash "$R" 2>&1 | tail -1 | cut -c1-5)" "Exit:"
eq "run id with a slash: 64" "$(rc bash "$R" write ../etc)" 64
eq "run id with a dot: 64" "$(rc bash "$R" remove run.a)" 64
eq "run id with a space: 64" "$(rc bash "$R" write 'run a')" 64
eq "misuse wrote nothing" "$([ -e "$WF_RUNS_DIR" ] && echo made || echo absent)" "absent"

# ---- not an Orca chat: exit 0, nothing written ----
out=$(env -u ORCA_STRUCTURED_SESSION bash "$R" write run_t 2>&1); code=$?
eq "terminal (no ORCA_STRUCTURED_SESSION): exit 0, not registered" "$code/$(printf '%s' "$out" | grep -c '^not registered: ')/$(files)" "0/1/"
out=$(ORCA_AGENT_SESSION_ID= bash "$R" write run_t 2>&1); code=$?
eq "no ORCA_AGENT_SESSION_ID: exit 0, not registered" "$code/$(printf '%s' "$out" | grep -c '^not registered: ')/$(files)" "0/1/"
out=$(ORCA_AGENT_SESSION_ID='bad id;x' bash "$R" write run_t 2>&1); code=$?
eq "a malformed session id: exit 1, nothing written" "$code/$(files)" "1/"

# ---- no repo: exit 1, nothing written ----
mkdir -p "$T/norepo" "$T/nogh"; printf '#!/bin/sh\nexit 1\n' >"$T/nogh/gh"; chmod +x "$T/nogh/gh"
out=$(cd "$T/norepo" && WF_REPO= PATH="$T/nogh:$PATH" bash "$R" write run_t 2>&1); code=$?
eq "no repo: exit 1, nothing written" "$code/$(files)" "1/"

# ---- unwritable directory: exit 1, no partial file ----
mkdir -p "$WF_RUNS_DIR"; chmod 555 "$WF_RUNS_DIR"
out=$(bash "$R" write run_ro 2>&1); code=$?
chmod 755 "$WF_RUNS_DIR"
eq "unwritable directory: exit 1, no file" "$code/$(files)" "1/"

# ---- the default directory ----
out=$(env -u WF_RUNS_DIR HOME="$T/home" bash "$R" write run_h 2>&1)
eq "default directory: ~/.claude/aw-runs" "$out" "registered: $T/home/.claude/aw-runs/run_h.json"

echo "register.sh: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
