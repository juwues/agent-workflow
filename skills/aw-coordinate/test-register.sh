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
# a stubbed orca (never the machine's real chats); both calls must name this machine's Orca (`--environment local`).
# `agent list --json` prints $T/orca-out and exits with $T/orca-rc. `agent show --id <id> --json` answers like the real
# CLI for an unknown chat (the agent_unknown envelope, exit 1), unless $T/show/<id> exists: then it prints that file (a
# known chat: ok true with places [] (closed or asleep) or one place (open)) and exits with $T/show-rc; $T/rewrite (a
# path) is rewritten first, as a resume would. `agent read` is not stubbed: prune must not use it (Orca keeps closed
# chats readable), so a call to it exits 2.
mkdir -p "$T/stub" "$T/show"
cat >"$T/stub/orca" <<EOF
#!/bin/sh
T='$T'
case " \$* " in *" --environment local "*) ;; *) exit 2 ;; esac
case " \$* " in *" --json "*) ;; *) exit 2 ;; esac
case "\$1 \$2" in
"agent list") cat "\$T/orca-out" 2>/dev/null; exit "\$(cat "\$T/orca-rc" 2>/dev/null || echo 0)" ;;
"agent show") [ "\$3" = --id ] || exit 2; id=\$4
  if [ -e "\$T/rewrite" ]; then printf '{"orca_session_id": "%s", "written": "%s"}' 77777777-0000-0000-0000-000000000000 2020-02-02T00:00:00Z >"\$(cat "\$T/rewrite")"; fi
  if [ -e "\$T/show/\$id" ]; then cat "\$T/show/\$id"; exit "\$(cat "\$T/show-rc" 2>/dev/null || echo 0)"; fi
  printf '{"id":"37b8c208","ok":false,"error":{"code":"agent_unknown","message":"No agent %s on this Orca. If it runs on another host, run this there or add --environment <host>.","data":{"effectsApplied":false}},"_meta":{"runtimeId":"9073f661"}}\\n' "\$id"
  exit 1 ;;
*) exit 2 ;;
esac
EOF
chmod +x "$T/stub/orca"; export PATH="$T/stub:$PATH"
# chats <id>...: the list Orca prints with these chats on the local host
chats() { jq -n --args '{ok: true, result: {agents: [$ARGS.positional[] | {orcaSessionId: ., kind: "chat", hostId: "local"}], truncated: false, hostScope: {hostIds: ["local"], omittedHostIds: []}}}' "$@" >"$T/orca-out"; echo 0 >"$T/orca-rc"; }
chats "$ORCA_AGENT_SESSION_ID" 99999999-0000-0000-0000-000000000000 77777777-0000-0000-0000-000000000000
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

# ---- prune: a killed coordinator's registration (chat not listed, gone from Orca, written more than 7 days ago) ----
P="$T/prune"; OLD=2020-01-01T00:00:00Z; NOW=$(date -u +%Y-%m-%dT%H:%M:%SZ)
DEAD=dddddddd-0000-0000-0000-000000000000; LIVE=$ORCA_AGENT_SESSION_ID
reg() { mkdir -p "$P"; jq -n --arg r "$1" --arg s "$2" --arg w "$3" '{run: $r, repo: "acme/widgets", orca_session_id: $s, written: $w}' >"$P/$1.json"; }
pfiles() { ls -A "$P" 2>/dev/null | tr '\n' ' ' | sed 's/ $//'; }
prune() { WF_RUNS_DIR="$P" bash "$R" prune "$@"; }
reg dead_old "$DEAD" "$OLD"
reg dead_new "$DEAD" "$NOW"
reg live_old "$LIVE" "$OLD"
printf '{"run": "no_written", "orca_session_id": "%s"}' "$DEAD" >"$P/no_written.json"
reg bad_written "$DEAD" yesterday
printf '[{"orca_session_id": "%s", "written": "%s"}]' "$DEAD" "$OLD" >"$P/array.json"
printf 'not json' >"$P/junk.json"
reg locked "$DEAD" "$OLD"; chmod 000 "$P/locked.json"
reg tmp "$DEAD" "$OLD"; mv "$P/tmp.json" "$P/.register.abc123"
reg notes "$DEAD" "$OLD"; mv "$P/notes.json" "$P/notes.txt"
out=$(prune 2>&1); code=$?
eq "prune: exit 0, one line for the removed file" "$code/$out" "0/pruned: $P/dead_old.json (chat $DEAD gone from Orca, written $OLD)"
eq "prune: only the killed coordinator's file is gone" "$(pfiles)" ".register.abc123 array.json bad_written.json dead_new.json junk.json live_old.json locked.json no_written.json notes.txt"
out=$(prune 2>&1); code=$?
eq "prune again: exit 0, nothing removed, silent" "$code/$out/$(pfiles | wc -w | tr -d ' ')" "0//9"
chmod 644 "$P/locked.json"; rm -f "$P/locked.json"

# not listed but known to Orca: kept, whatever its age. Orca keeps closed chats, and a chat asleep mid-turn shows no
# place either (places come from live pane status), so a chat is gone only when Orca does not know it at all
ASLEEP=aaaaaaaa-0000-0000-0000-000000000000
place() { printf '{"ok": true, "result": {"orcaSessionId": "%s", "kind": "chat", "places": [{"orcaSessionId": "%s", "kind": "chat", "state": "done"}]}}' "$1" "$1"; }
reg asleep_old "$ASLEEP" "$OLD"; place "$ASLEEP" >"$T/show/$ASLEEP"
out=$(prune 2>&1); code=$?
eq "a known chat with one place (open): kept" "$code/$out/$([ -e "$P/asleep_old.json" ] && echo kept)" "0//kept"
printf '{"ok": true, "result": {"orcaSessionId": "%s", "kind": "chat", "places": []}}' "$ASLEEP" >"$T/show/$ASLEEP"
out=$(prune 2>&1); code=$?
eq "a known chat with places [] (closed or asleep): kept, silent" "$code/$out/$([ -e "$P/asleep_old.json" ] && echo kept)" "0//kept"
printf '{"ok": true, "result": {"orcaSessionId": "%s", "kind": "chat"}}' "$ASLEEP" >"$T/show/$ASLEEP"
out=$(prune 2>&1); code=$?
eq "a known chat without a places array: kept, silent" "$code/$out/$([ -e "$P/asleep_old.json" ] && echo kept)" "0//kept"
# unknown to Orca (the stub's default answer, ok false agent_unknown, exit 1): the only proof of gone
rm -f "$T/show/$ASLEEP"
out=$(prune 2>&1); code=$?
eq "a chat Orca does not know (agent_unknown): pruned, exit 0" "$code/$out/$([ -e "$P/asleep_old.json" ] && echo kept || echo gone)" "0/pruned: $P/asleep_old.json (chat $ASLEEP gone from Orca, written $OLD)/gone"
# `agent show` fails or answers something unparsable: no proof the chat is gone, kept
reg asleep_old "$ASLEEP" "$OLD"
printf 'Error: socket closed\n' >"$T/show/$ASLEEP"; echo 1 >"$T/show-rc"
out=$(prune 2>&1); code=$?
eq "agent show fails: kept, exit 1, said so" "$code/$(printf '%s' "$out" | grep -c 'gave no verdict on chat')/$([ -e "$P/asleep_old.json" ] && echo kept)" "1/1/kept"
echo 0 >"$T/show-rc"
printf '{"ok": false, "error": {"code": "runtime_unavailable"}}' >"$T/show/$ASLEEP"
out=$(prune 2>&1); code=$?
eq "agent show with another error code: kept" "$code/$([ -e "$P/asleep_old.json" ] && echo kept)" "0/kept"
rm -f "$P/asleep_old.json" "$T/show/$ASLEEP" "$T/show-rc"
# a chat id Orca could misread as an option or a path: never asked about, kept
reg odd_old "--json" "$OLD"; reg odd2_old "../x" "$OLD"
out=$(prune 2>&1); code=$?
eq "an odd chat id: kept" "$code/$([ -e "$P/odd_old.json" ] && echo kept)/$([ -e "$P/odd2_old.json" ] && echo kept)" "0/kept/kept"
rm -f "$P/odd_old.json" "$P/odd2_old.json"
# rewritten while Orca answered (another chat resumed the Run and wrote it): the new registration stays
reg dead_old "$DEAD" "$OLD"; echo "$P/dead_old.json" >"$T/rewrite"
out=$(prune 2>&1); code=$?
rm -f "$T/rewrite"
eq "rewritten during the check: kept, the new content, no aside file left" "$code/$out/$(jq -r .orca_session_id "$P/dead_old.json")/$(ls -A "$P" | grep -c '^\.prune\.')" "0//77777777-0000-0000-0000-000000000000/0"
rm -f "$P/dead_old.json"

# the chat list cannot be trusted: nothing removed, exit 1, a `prune skipped:` line on stderr
reg dead_old "$DEAD" "$OLD"
skipped() { # <label>
  out=$(prune 2>&1 >/dev/null); code=$?
  eq "untrusted list ($1): exit 1, skipped, file kept" "$code/$(printf '%s' "$out" | grep -c '^prune skipped: ')/$([ -e "$P/dead_old.json" ] && echo kept)" "1/1/kept"
}
rm -f "$T/orca-out"; echo 127 >"$T/orca-rc"; skipped "orca missing"
chats "$LIVE"; echo 1 >"$T/orca-rc"; skipped "orca exits 1 after printing a list"
printf 'Error: Orca is not running\n' >"$T/orca-out"; echo 0 >"$T/orca-rc"; skipped "not JSON"
chats "$LIVE"; jq '.ok = false' "$T/orca-out" >"$T/o" && mv "$T/o" "$T/orca-out"; skipped "ok false"
chats "$LIVE"; jq 'del(.result.agents)' "$T/orca-out" >"$T/o" && mv "$T/o" "$T/orca-out"; skipped "no agents array"
chats "$LIVE"; jq '.result.truncated = true' "$T/orca-out" >"$T/o" && mv "$T/o" "$T/orca-out"; skipped "truncated"
chats 99999999-0000-0000-0000-000000000000; skipped "this chat not in the list"
chats "$LIVE"; jq '.result.hostScope.hostIds = ["remote-1"]' "$T/orca-out" >"$T/o" && mv "$T/o" "$T/orca-out"; skipped "another host's list (ORCA_ENVIRONMENT)"
# outside an Orca chat there is no own session to look for: a complete list is enough
chats "$LIVE"; out=$(env -u ORCA_AGENT_SESSION_ID WF_RUNS_DIR="$P" bash "$R" prune 2>&1); code=$?
eq "prune outside a chat, complete list: removed" "$code/$(printf '%s' "$out" | grep -c '^pruned: ')/$([ -e "$P/dead_old.json" ] && echo kept)" "0/1/"
# an older list without the truncated field is complete
reg dead_old "$DEAD" "$OLD"; chats "$LIVE"; jq 'del(.result.truncated)' "$T/orca-out" >"$T/o" && mv "$T/o" "$T/orca-out"
out=$(prune 2>&1); code=$?
eq "list without a truncated field: removed" "$code/$([ -e "$P/dead_old.json" ] && echo kept)" "0/"
# no directory: nothing to prune, Orca not asked
rm -f "$T/orca-out"; echo 127 >"$T/orca-rc"
out=$(WF_RUNS_DIR="$T/none" bash "$R" prune 2>&1); code=$?
eq "prune with no directory: exit 0, nothing created" "$code/$out/$([ -e "$T/none" ] && echo made)" "0//"

# write prunes too: its own file stays, the dead one goes, exit 0 either way
chats "$LIVE" 99999999-0000-0000-0000-000000000000 77777777-0000-0000-0000-000000000000
reg dead_old "$DEAD" "$OLD"
out=$(WF_RUNS_DIR="$P" bash "$R" write run_w 2>&1); code=$?
eq "write: registered and pruned, exit 0" "$code/$(printf '%s\n' "$out" | grep -c '^registered: ')/$(printf '%s\n' "$out" | grep -c '^pruned: ')/$([ -e "$P/dead_old.json" ] && echo kept)/$([ -e "$P/run_w.json" ] && echo written)" "0/1/1//written"
reg dead_old "$DEAD" "$OLD"; rm -f "$T/orca-out"; echo 1 >"$T/orca-rc"
out=$(WF_RUNS_DIR="$P" bash "$R" write run_w 2>&1); code=$?
eq "write with an untrusted list: still registered, exit 0, prune skipped, dead file kept" "$code/$(printf '%s\n' "$out" | grep -c '^registered: ')/$(printf '%s\n' "$out" | grep -c '^prune skipped: ')/$([ -e "$P/dead_old.json" ] && echo kept)" "0/1/1/kept"
# a listed chat's registration stays whatever its age (write's own file is such a one: a list without this chat is untrusted)
chats "$LIVE"
reg run_w "$LIVE" "$OLD"
out=$(WF_RUNS_DIR="$P" bash "$R" prune 2>&1); code=$?
eq "an old registration of a listed chat: kept" "$code/$([ -e "$P/run_w.json" ] && echo kept)" "0/kept"

# a directory where nothing can be removed: exit 1, the file stays
reg dead_old "$DEAD" "$OLD"; chmod 555 "$P"
out=$(prune 2>&1); code=$?
chmod 755 "$P"
eq "prune in a read-only directory: exit 1, kept" "$code/$([ -e "$P/dead_old.json" ] && echo kept)" "1/kept"

# two prunes at once (two chats starting Runs): both exit 0, every dead file gone
rm -f "$P/dead_old.json"; i=0; while [ $i -lt 40 ]; do reg "dead_$i" "$DEAD" "$OLD"; i=$((i + 1)); done
prune >"$T/p1" 2>&1 & p1=$!
prune >"$T/p2" 2>&1 & p2=$!
wait $p1; c1=$?; wait $p2; c2=$?
# (not "reported once": on some filesystems two racing unlinks of one file both succeed)
eq "concurrent prunes: both exit 0, no dead file left, no error line" "$c1/$c2/$(ls "$P" | grep -c '^dead_[0-9]')/$(cat "$T/p1" "$T/p2" | grep -vc '^pruned: ')" "0/0/0/0"

eq "prune with an argument: 64" "$(rc prune run_a)" 64
rm -rf "$P"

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
