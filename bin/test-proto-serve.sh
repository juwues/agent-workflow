#!/usr/bin/env bash
# Tests for proto-serve.sh (start, adopt, start again after a kill, stop, prune, registry cleanup) with a dummy
# server (dummy-server.py) instead of npm and a stubbed `gh`. Run: bash bin/test-proto-serve.sh
set -u
DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
T=$(cd "$(mktemp -d)" && pwd -P)
export WF_GLOBAL_SETTINGS="$T/no-global-settings.sh" # never the real ~/.claude settings
export DUMMY_SERVER="$DIR/dummy-server.py" # not `python3 -m http.server`: see the fixture's docstring
export WF_PROTO_DIR="$T/state" WF_PROTO_CMD='python3 "$DUMMY_SERVER" "$PORT"' WF_PROTO_WAIT=10
export PATH="$T/bin:$PATH" STUB="$T/stub"
mkdir -p "$T/bin" "$STUB" "$T/wt-a" "$T/wt-b"
cd "$T" || exit 1
P=$DIR/proto-serve.sh
REG=$WF_PROTO_DIR/servers.tsv
fail=0; n=0
eq() { n=$((n + 1)); [ "$2" = "$3" ] || { fail=$((fail + 1)); echo "FAIL [$1] want '$3' got '$2'"; }; }
free_port() { python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])'; }
# $1 consecutive ports (the block at $2 is tried first, else random), all bindable and without a listener, printed as the first one. Taken from 20000-30000, below the
# kernel's default ephemeral range (macOS 49152+, Linux 32768+; a host that widened it can still collide), where a parallel suite's `free_port` or an outgoing connection never
# lands, so a test that asserts exact neighbours (`port` hands out X, X+1, X+2: it skips every listener) cannot meet a foreign one (#219).
free_block() {
  local n=$1 first=${2:-} try base i
  for try in $(seq 1 50); do
    base=$first; first=
    [ -n "$base" ] || base=$(python3 -c "import random, sys; print(random.randint(20000, 30000 - int(sys.argv[1])))" "$n")
    python3 -c '
import socket, sys
socks = []
for p in range(int(sys.argv[1]), int(sys.argv[1]) + int(sys.argv[2])):
    s = socket.socket(); socks.append(s)
    s.bind(("127.0.0.1", p))
' "$base" "$n" 2>/dev/null || continue
    for ((i = 0; i < n; i++)); do [ -z "$(up $((base + i)))" ] || continue 2; done
    echo "$base"; return 0
  done
  echo "free_block: no free block of $n ports" >&2; return 1
}
up() { lsof -nP -tiTCP:"$1" -sTCP:LISTEN 2>/dev/null | head -1; }
count() { local c; c=$(grep -c . "$REG" 2>/dev/null); echo "${c:-0}"; }
cleanup() { for p in ${PORTS:-}; do pids=$(lsof -nP -tiTCP:"$p" -sTCP:LISTEN 2>/dev/null); [ -z "$pids" ] || kill $pids 2>/dev/null; done; rm -rf "$T"; }
trap cleanup EXIT
A=$(free_port); B=$(free_port); C=$(free_port); PORTS="$A $B $C"

# #219: the helper under the `port` tests skips a block that holds a listener (deterministic: the busy port is the 2nd of the first candidate)
L=$(free_block 1); PORTS="$PORTS $L"
(cd "$T/wt-b" && exec python3 "$DUMMY_SERVER" "$L" >/dev/null 2>&1) &
disown $!; for _ in $(seq 1 50); do [ -n "$(up "$L")" ] && break; sleep 0.1; done
eq "free_block: the stray listener is up" "$([ -n "$(up "$L")" ] && echo up || echo down)" up
K=$(free_block 3 "$((L - 1))"); rc=$?
case $K in '' | *[!0-9]*) K=0 ;; esac
eq "free_block: a block with a listener inside is skipped" "$rc:$([ "$K" -gt 0 ] && { [ "$L" -lt "$K" ] || [ "$L" -gt "$((K + 2))" ]; } && echo clear || echo overlaps)" "0:clear"
kill "$(up "$L")" 2>/dev/null

# #184: a test run (WF_TEST_RUN) without its own WF_PROTO_DIR never falls back to the real registry, whatever the command
mkdir -p "$T/home"
for c in "port 5" "list" "stop 5" "prune" "start 5 $T/wt-a 1"; do
  # shellcheck disable=SC2086 # the command words split on purpose
  env -u WF_PROTO_DIR WF_TEST_RUN=1 HOME="$T/home" bash "$P" $c >"$T/out" 2>&1; rc=$?
  eq "WF_TEST_RUN without WF_PROTO_DIR: '$c' exits 64 and names WF_PROTO_DIR" "$rc:$(grep -c WF_PROTO_DIR "$T/out")" "64:1"
done
eq "WF_TEST_RUN without WF_PROTO_DIR: no registry created under HOME" "$([ -e "$T/home/.claude" ] && echo created || echo none)" none
WF_TEST_RUN=1 bash "$P" list >/dev/null 2>&1; eq "WF_TEST_RUN with WF_PROTO_DIR works" $? 0
env -u WF_PROTO_DIR WF_TEST_RUN=0 HOME="$T/home" bash "$P" list >/dev/null 2>&1; eq "only WF_TEST_RUN=1 arms the guard" $? 0
env -u WF_PROTO_DIR -u WF_TEST_RUN HOME="$T/home" bash "$P" port 5 >/dev/null 2>&1; eq "no WF_TEST_RUN: the default registry is used as before" "$?:$([ -s "$T/home/.claude/proto-serve/servers.tsv" ] && echo reg || echo none)" 0:reg

# gh stub: `issue view <n> ... --json state,labels --jq` answers from $STUB/issue-<n> ("OPEN needs-decision", "CLOSED", "fail")
cat >"$T/bin/gh" <<'STUB'
#!/usr/bin/env bash
[ "$1 $2" = "issue view" ] || exit 1
f=$STUB/issue-$3; [ -f "$f" ] && [ "$(cat "$f")" != fail ] || exit 1
cat "$f"
STUB
chmod +x "$T/bin/gh"

# start: detached, listening, registered
bash "$P" start 101 "$T/wt-a" "$A" >"$T/out" 2>&1; eq "start exits 0" $? 0
[ -n "$(up "$A")" ]; eq "start: the port listens" $? 0
eq "start: one registry line" "$(count)" 1
eq "start: registry has issue, port and worktree" "$(cut -f1,3,4 "$REG")" "$(printf '101\t%s\t%s' "$A" "$T/wt-a")"
pid=$(cut -f5 "$REG")
eq "start: own session (pgid = pid)" "$(ps -o pgid= -p "$pid" | tr -d ' ')" "$pid"
eq "start: list says up" "$(bash "$P" list | grep -c "port $A.*up")" 1
eq "start: serves the worktree" "$(lsof -a -p "$(up "$A")" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p')" "$T/wt-a"

# start again: nothing restarted, still one line
bash "$P" start 101 "$T/wt-a" "$A" >"$T/out" 2>&1; eq "restart start exits 0" $? 0
eq "start twice: same pid" "$(cut -f5 "$REG")" "$pid"
eq "start twice: one registry line" "$(count)" 1

# after a kill (a reboot, a crash): list says down, start with the same arguments relaunches it; ensure is gone
kill -KILL -- "-$pid" 2>/dev/null; sleep 0.5
eq "kill: port is down" "$(up "$A")" ""
eq "kill: list says down" "$(bash "$P" list | grep -c "port $A.*down")" 1
bash "$P" start 101 "$T/wt-a" "$A" >"$T/out" 2>&1; eq "start after a kill exits 0" $? 0
[ -n "$(up "$A")" ]; eq "start after a kill: listening again" $? 0
pid2=$(cut -f5 "$REG"); [ "$pid2" != "$pid" ]; eq "start after a kill: new pid registered" $? 0
eq "start after a kill: still one registry line" "$(count)" 1
bash "$P" ensure >"$T/out" 2>&1; eq "ensure is removed: usage exit" $? 64
eq "usage no longer names ensure" "$(grep -c ensure "$T/out")" 0

# a port in the workers' range is refused; a bad issue or worktree too
bash "$P" start 5 "$T/wt-a" 3102 >/dev/null 2>&1; eq "worker-range port refused" $? 64
bash "$P" start x "$T/wt-a" "$B" >/dev/null 2>&1; eq "bad issue refused" $? 64
bash "$P" start 5 "$T/nope" "$B" >/dev/null 2>&1; eq "missing worktree refused" $? 64
eq "refusals register nothing" "$(count)" 1
bash "$P" start 5 "$T/wt-b" "$A" >/dev/null 2>&1; eq "port in use by another worktree refused" $? 64

# adopt: a server already running on the port is registered, not restarted
(cd "$T/wt-b" && exec python3 "$DUMMY_SERVER" "$B" >/dev/null 2>&1) &
disown $!
for _ in $(seq 1 50); do [ -n "$(up "$B")" ] && break; sleep 0.1; done
bash "$P" start 202 "$T/wt-b" "$B" >"$T/out" 2>&1; eq "adopt exits 0" $? 0
eq "adopt: says so" "$(grep -c 'already running' "$T/out")" 1
eq "adopt: registered with the listener's pid" "$(awk -F'\t' -v p="$B" '$3 == p {print $5}' "$REG")" "$(up "$B")"
eq "adopt: two registry lines" "$(count)" 2

# stop: server killed, line gone; unknown issue is a no-op
bash "$P" stop 202 >"$T/out" 2>&1; eq "stop exits 0" $? 0
eq "stop: port closed" "$(up "$B")" ""
eq "stop: registry line removed" "$(grep -c "	$B	" "$REG")" 0
bash "$P" stop 101 >/dev/null 2>&1
eq "stop: first server closed" "$(up "$A")" ""
eq "stop: registry empty" "$(count)" 0
bash "$P" stop 999 >/dev/null 2>&1; eq "stop of an unregistered issue exits 0" $? 0

# several issues on one server: the last one to stop ends it
bash "$P" start 301,302 "$T/wt-a" "$C" >/dev/null 2>&1
bash "$P" stop 301 >"$T/out" 2>&1
[ -n "$(up "$C")" ]; eq "shared server survives the first stop" $? 0
eq "shared server keeps the other issue" "$(cut -f1 "$REG")" 302
bash "$P" stop 302 >/dev/null 2>&1
eq "shared server ends with its last issue" "$(up "$C")" ""
eq "shared server: registry empty" "$(count)" 0

# a server that dies at once: exit 1, nothing registered
WF_PROTO_CMD=false bash "$P" start 501 "$T/wt-a" "$A" >"$T/out" 2>&1; eq "dead on start exits 1" $? 1
eq "dead on start: nothing registered" "$(count)" 0

# a stranger on the port is neither adopted nor killed; a stale pid that is not ours is left alone
F=$(free_port); PORTS="$PORTS $F"; mkdir -p "$T/elsewhere"
(cd "$T/elsewhere" && exec python3 "$DUMMY_SERVER" "$F" >/dev/null 2>&1) &
disown $!; for _ in $(seq 1 50); do [ -n "$(up "$F")" ] && break; sleep 0.1; done
bash "$P" start 801 "$T/wt-a" "$F" >"$T/out" 2>&1; eq "start refuses a port used by another program" $? 1
eq "refused start registers nothing" "$(count)" 0
printf '801\t-\t%s\t%s\t%s\n' "$F" "$T/wt-a" "$(up "$F")" >"$REG"
bash "$P" stop 801 >/dev/null 2>&1
[ -n "$(up "$F")" ]; eq "stop leaves a server that does not run in the worktree" $? 0
kill "$(up "$F")"; : >"$REG"
(cd / && exec python3 -I -c 'import os; os.setsid(); os.execvp("sleep", ["sleep", "30"])') &
SL=$!; disown "$SL"; sleep 0.5
printf '802\t-\t%s\t%s\t%s\n' "$F" "$T/wt-a" "$SL" >"$REG"
bash "$P" stop 802 >/dev/null 2>&1
kill -0 "$SL" 2>/dev/null; eq "stop leaves a stale pid that now belongs to another process" $? 0
kill "$SL" 2>/dev/null; : >"$REG"

# the start command is the project's: {port} replaced, a compound command, a server that ignores the port, a slow one
D=$(free_port); E=$(free_port); G=$(free_port); PORTS="$PORTS $D $E $G"; mkdir -p "$T/wt-a/sub"
export WF_PROTO_CMD='python3 "$DUMMY_SERVER" {port}'
bash "$P" start 1001 "$T/wt-a" "$D" >/dev/null 2>&1; eq "{port} command: first server starts" $? 0
bash "$P" start 1002 "$T/wt-b" "$E" >/dev/null 2>&1; eq "{port} command: second server starts next to it" $? 0
[ -n "$(up "$D")" ] && [ -n "$(up "$E")" ]; eq "{port} command: both listen" $? 0
eq "{port} command: two registry lines" "$(count)" 2
bash "$P" stop 1001 >/dev/null 2>&1
[ -z "$(up "$D")" ] && [ -n "$(up "$E")" ]; eq "stopping one preview leaves the other up" $? 0
bash "$P" stop 1002 >/dev/null 2>&1
export WF_PROTO_CMD='cd sub && python3 "$DUMMY_SERVER" "$PORT"'
bash "$P" start 1003 "$T/wt-a" "$D" >/dev/null 2>&1; eq "compound command: starts" $? 0
eq "compound command: serves from the subfolder" "$(lsof -a -p "$(up "$D")" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p')" "$T/wt-a/sub"
bash "$P" stop 1003 >/dev/null 2>&1; eq "compound command: stop closes the port" "$(up "$D")" ""
export WF_PROTO_CMD='python3 "$DUMMY_SERVER" '"$G"
WF_PROTO_WAIT=2 bash "$P" start 1004 "$T/wt-a" "$D" >"$T/out" 2>&1; eq "a server that ignores the port: start exits 1" $? 1
grep -q "listens on port $G but not on $D" "$T/out"; eq "ignores the port: names the port it opened" $? 0
grep -q '{port}' "$T/out"; eq "ignores the port: says how to pass it" $? 0
eq "ignores the port: nothing registered" "$(count)" 0
eq "ignores the port: the stray server is stopped" "$(up "$G")" ""
export WF_PROTO_CMD='exec sleep 30'
WF_PROTO_WAIT=1 bash "$P" start 1005 "$T/wt-a" "$D" >"$T/out" 2>&1; eq "a server not listening yet: still starting, exit 0" $? 0
grep -q "still starting" "$T/out"; eq "still starting: says so" $? 0
grep -q "has to take it" "$T/out"; eq "still starting: names the start command's job" $? 0
eq "still starting: registered" "$(count)" 1
bash "$P" stop 1005 >/dev/null 2>&1; eq "still starting: stop ends it and unregisters" "$(count)" 0
# a failed start gives a port reserved by `port` back as a reservation (the user's preview link must not change)
export WF_PROTO_PORTS="$D-$((D + 0))"; bash "$P" port 1007 >/dev/null 2>&1
export WF_PROTO_CMD='python3 "$DUMMY_SERVER" '"$G"
WF_PROTO_WAIT=2 bash "$P" start 1007 "$T/wt-a" "$D" >/dev/null 2>&1
eq "failed start keeps the reservation" "$(grep -c "^1007	.*	$D	-	0$" "$REG")" 1
WF_PROTO_CMD=false bash "$P" start 1007 "$T/wt-a" "$D" >/dev/null 2>&1
eq "a start that died at once keeps the reservation too" "$(grep -c "^1007	.*	$D	-	0$" "$REG")" 1
bash "$P" stop 1007 >/dev/null 2>&1; unset WF_PROTO_PORTS
export WF_PROTO_CMD='python3 "$DUMMY_SERVER" "$PORT"'
# without the env var the project's config decides
export WF_PROTO_CMD='python3 "$DUMMY_SERVER" "$PORT"'
R=$T/cfg-repo; mkdir -p "$R/.claude"; git init -q "$R"
printf '%s\n' "WF_PROTO_CMD='cd sub && python3 \"\$DUMMY_SERVER\" {port}'" >"$R/.claude/issue-workflow.sh"; mkdir -p "$R/sub"
(cd "$R" && env -u WF_PROTO_CMD bash "$P" start 1006 "$R" "$D" >/dev/null 2>&1); eq "config command: starts" $? 0
eq "config command: the project's command ran (cwd is its subfolder)" "$(lsof -a -p "$(up "$D")" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p')" "$R/sub"
bash "$P" stop 1006 >/dev/null 2>&1; eq "config command: stopped" "$(count)$(up "$D")" 0

# port: reserves a preview port per issue (stable, distinct, skipped when taken), start fills it in, prune frees stale ones
X=$(free_block 3) || exit 1; PORTS="$PORTS $X $((X + 1)) $((X + 2))"; export WF_PROTO_PORTS="$X-$((X + 2))"
eq "port: first free port of the range" "$(bash "$P" port 901)" "$X"
eq "port: the same issue gets the same port" "$(bash "$P" port 901)" "$X"
eq "port: another issue gets the next one" "$(bash "$P" port 902)" "$((X + 1))"
eq "port: reservations are registered" "$(count)" 2
eq "port: list says reserved" "$(bash "$P" list | grep -c reserved)" 2
bash "$P" start 901 "$T/wt-a" "$X" >/dev/null 2>&1; eq "start fills in a reserved port" "$?" 0
[ -n "$(up "$X")" ]; eq "start on a reserved port serves it" $? 0
eq "start on a reserved port keeps one line for it" "$(grep -c "	$X	" "$REG")" 1
bash "$P" stop 902 >/dev/null 2>&1; eq "stop releases a reservation" "$(grep -c "	$((X + 1))	" "$REG")" 0
(cd "$T/wt-b" && exec python3 "$DUMMY_SERVER" "$((X + 1))" >/dev/null 2>&1) &
disown $!; for _ in $(seq 1 50); do [ -n "$(up "$((X + 1))")" ] && break; sleep 0.1; done
eq "port: a port someone listens on is skipped" "$(bash "$P" port 903)" "$((X + 2))"
kill "$(up "$((X + 1))")"; PORTS="$PORTS $X"
echo "OPEN waiting" >"$STUB/issue-901"; echo "OPEN design" >"$STUB/issue-903"
bash "$P" prune >"$T/out" 2>&1
eq "prune keeps a reservation of an open issue" "$(grep -c "	$((X + 2))	" "$REG")" 1
echo OPEN >"$STUB/issue-903"; bash "$P" prune >"$T/out" 2>&1
eq "prune frees a reservation once the issue left design" "$(grep -c "	$((X + 2))	" "$REG")" 0
bash "$P" port 903 >/dev/null; echo CLOSED >"$STUB/issue-903"; bash "$P" prune >"$T/out" 2>&1
eq "prune frees the reservation of a closed issue" "$(grep -c "	$((X + 2))	" "$REG")" 0
# #177: a reserved port a foreign listener took after assignment moves on; a started one never does
eq "port: next issue reserves the free port" "$(bash "$P" port 904)" "$((X + 1))"
(cd "$T/wt-b" && exec python3 "$DUMMY_SERVER" "$((X + 1))" >/dev/null 2>&1) &
disown $!; for _ in $(seq 1 50); do [ -n "$(up "$((X + 1))")" ] && break; sleep 0.1; done
eq "port: a reservation taken by a foreign listener moves to a free port" "$(bash "$P" port 904 2>/dev/null)" "$((X + 2))"
eq "port: the taken port is no longer reserved" "$(grep -c "	$((X + 1))	" "$REG")" 0
eq "port: a started server's port is never moved" "$(bash "$P" port 901)" "$X"
bash "$P" start 905 "$T/wt-a" "$((X + 1))" >"$T/out" 2>&1; eq "start on a foreign listener's port is refused" $? 1
eq "the refusal names the recovery" "$(grep -c "proto-serve.sh stop 905.*port 905" "$T/out")" 1
kill "$(up "$((X + 1))")"; bash "$P" stop 904 >/dev/null 2>&1
bash "$P" stop 901 >/dev/null 2>&1; eq "port test cleaned up" "$(count)$(up "$X")" 0
unset WF_PROTO_PORTS

# prune: stops what left Design or closed; a gh failure keeps the server
bash "$P" start 601 "$T/wt-a" "$A" >/dev/null 2>&1; bash "$P" start 602,603 "$T/wt-b" "$B" >/dev/null 2>&1
echo "OPEN waiting design" >"$STUB/issue-601"; echo "CLOSED waiting" >"$STUB/issue-602"; echo "OPEN waiting" >"$STUB/issue-603"
bash "$P" prune --dry-run >"$T/out" 2>&1; eq "prune --dry-run changes nothing" "$(count)" 2
bash "$P" prune >"$T/out" 2>&1
[ -n "$(up "$A")" ]; eq "prune: a waiting issue keeps its server" $? 0
[ -n "$(up "$B")" ]; eq "prune: a shared server keeps running while one issue waits" $? 0
eq "prune: the closed issue is dropped from the shared server" "$(awk -F'\t' -v p="$B" '$3 == p {print $1}' "$REG")" 603
echo "OPEN design" >"$STUB/issue-601"; echo fail >"$STUB/issue-603"
bash "$P" prune >"$T/out" 2>&1
[ -n "$(up "$B")" ]; eq "prune: gh failing keeps the server" $? 0
[ -n "$(up "$A")" ]; eq "prune: an answered issue still in design keeps its server (#177)" $? 0
echo "OPEN" >"$STUB/issue-601"; bash "$P" prune >"$T/out" 2>&1
eq "prune: an issue that left design (neither label) is stopped" "$(up "$A")" ""
echo "CLOSED" >"$STUB/issue-603"; bash "$P" prune >"$T/out" 2>&1
eq "prune: closed issue stops the last server" "$(up "$B")" ""
eq "prune: registry cleaned" "$(count)" 0

# hosted / unhost: the project's wf_proto_preview_url / wf_proto_preview_delete, run at the checkout's root
H=$T/hosted-repo; mkdir -p "$H/.claude/sub"; git init -q "$H"
(cd "$H/.claude/sub" && bash "$P" hosted proto/7-x >"$T/out" 2>&1); eq "hosted: a project without previews exits 2" $? 2
grep -q "no hosted previews" "$T/out"; eq "hosted: says why" $? 0
(cd "$H" && bash "$P" unhost proto/7-x >"$T/out" 2>&1); eq "unhost: nothing to remove without the hook" $? 0
cat >"$H/.claude/issue-workflow.sh" <<'CFG'
wf_proto_preview_url() { [ "$1" != proto/8-failed ] || return 1; echo "https://${1//\//-}.preview.test (from $(basename "$PWD"))"; }
wf_proto_preview_delete() { echo "deleted $1"; }
CFG
eq "hosted: the project's URL, run at its root" "$(cd "$H/.claude/sub" && bash "$P" hosted proto/7-x 2>&1)" "https://proto-7-x.preview.test (from hosted-repo)"
(cd "$H" && bash "$P" hosted proto/8-failed >/dev/null 2>&1); eq "hosted: no built preview exits 2" $? 2
eq "unhost: runs the project's delete" "$(cd "$H" && bash "$P" unhost proto/7-x 2>&1)" "deleted proto/7-x"

[ "$fail" = 0 ] && echo "test-proto-serve: all $n checks passed" || { echo "test-proto-serve: $fail of $n failed"; exit 1; }
