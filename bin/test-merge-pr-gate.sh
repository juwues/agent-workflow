#!/usr/bin/env bash
# Tests for merge-pr.sh gate (#233): the PR repo's project PreToolUse hooks for Bash run on `gh pr merge <pr> --merge` as
# Claude Code would run them in a session inside that repo, and a pass records the PR's head SHA for guard.sh. Real hook
# processes on a local checkout of acme/tools (bare origin under a github.com path), gh stubbed.
# Run: bash bin/test-merge-pr-gate.sh
set -u
DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=testkit.sh
. "$DIR/testkit.sh" # $T, isolation (WF_GATE_DIR in $T), pinned git, gh stub, eq
q() { git -c user.email=t@t -c user.name=t "$@"; }

# acme/tools: main checkout $T/B (the hooks come from here), PR worktree $T/Bwt with settings of its own (never read)
mkdir -p "$T/github.com/acme" "$T/home"
git init -q --bare "$T/github.com/acme/tools.git"; git clone -q "$T/github.com/acme/tools.git" "$T/B" 2>/dev/null
(cd "$T/B" && q checkout -q -b main && echo a >a && q add -A && q commit -qm init && q push -q origin main 2>/dev/null &&
  q worktree add -q -b feat/5-x "$T/Bwt" 2>/dev/null)
mkdir -p "$T/B/.claude" "$T/Bwt/.claude"

SHA1=1111111111111111111111111111111111111111
SHA2=2222222222222222222222222222222222222222
echo OPEN >"$T/state"; echo "$SHA1" >"$T/head"
fx_gh_stub <<'EOF'
  "pr view 5 --json"*) [ ! -f "$T/ghdown" ] || { echo "HTTP 502: Bad Gateway" >&2; exit 1; } # $T/ghdown: GitHub is down
    j=$(printf '{"state":"%s","headRefOid":"%s"}' "$(cat "$T/state")" "$(cat "$T/head")")
    a="$*"; case "$a" in *" -q "*) jq -r "${a##* -q }" <<<"$j" ;; *) echo "$j" ;; esac ;; # -q <filter> as gh applies it
  "pr view 6 --json state,headRefOid") echo "no PR 6" >&2; exit 1 ;;
EOF

# h.sh <name> <mode>: a project hook stub; it logs its run, stdin, CLAUDE_PROJECT_DIR and cwd, then acts by <mode>
cat >"$T/h.sh" <<'EOF'
#!/usr/bin/env bash
name=$1
echo "$name" >>"$T/ran"
cat >"$T/in.$name"
printf '%s|%s\n' "${CLAUDE_PROJECT_DIR:-unset}" "$PWD" >"$T/env.$name"
case $2 in
  ok) exit 0 ;;
  block2) echo "E2E failed: spec board" >&2; exit 2 ;;
  err1) echo "boom" >&2; exit 1 ;;
  deny) echo '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"no E2E pass"}}' ;;
  ask) echo '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"ask","permissionDecisionReason":"confirm"}}' ;;
  allow) echo '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow"}}' ;;
  blockjson) echo '{"decision":"block","reason":"old style block"}' ;;
  stop) echo '{"continue":false,"stopReason":"halt"}' ;;
  text) echo "Running E2E (cached per head)"; echo '{ a log line, not the decision' ;;
  badjson) echo '{not json' ;;
  slow) sleep 30 & echo $! >"$T/child.pid"; wait ;;
  move) echo 2222222222222222222222222222222222222222 >"$T/head" ;;
  ghdown) touch "$T/ghdown" ;;
esac
EOF
chmod +x "$T/h.sh"
# hook <name> <mode> [timeout]: one hooks[] entry running h.sh
hook() { jq -nc --arg c "\"\$T\"/h.sh $1 $2" --argjson t "${3:-null}" '{type: "command", command: $c} + (if $t == null then {} else {timeout: $t} end)'; }
# settings <file> <PreToolUse entries as a JSON array>
settings() { jq -n --argjson e "$2" '{hooks: {PreToolUse: $e}}' >"$1"; }
reset() { rm -f "$T/ran" "$T"/in.* "$T"/env.* "$T/B/.claude/settings.json" "$T/B/.claude/settings.local.json"; rm -rf "$WF_GATE_DIR"; echo "$SHA1" >"$T/head"; echo OPEN >"$T/state"; }
gate() { out=$(cd "$T/home" && bash "$DIR/merge-pr.sh" gate "$@" 2>&1); rc=$?; }
c() { printf '%s' "$out" | grep -c -- "$1"; }
REC="$WF_GATE_DIR/acme/tools/5"
rec() { cat "$REC" 2>/dev/null || echo none; }
ran() { cat "$T/ran" 2>/dev/null | tr '\n' ' ' | sed 's/ $//'; }

# misuse: refused before any hook runs, nothing recorded
reset; settings "$T/B/.claude/settings.json" "[{\"matcher\":\"Bash\",\"hooks\":[$(hook a ok)]}]"
gate -C "$T/B"; eq "no PR number" "$rc:$(c 'gate <pr>')" "64:1"
gate x5 -C "$T/B"; eq "PR not a number" "$rc:$(c 'gate <pr>')" "64:1"
gate 6 -C "$T/B"; eq "gh pr view fails: refused, no hook ran, no record" "$rc:$(c 'gh pr view 6 failed'):$(ran):$(rec)" "64:1::none"
echo MERGED >"$T/state"; gate 5 -C "$T/B"; eq "PR not open: refused, no hook ran, no record" "$rc:$(c 'is not open'):$(ran):$(rec)" "64:1::none"

# no project hook: nothing to run, the head is recorded, the merge line printed
reset; gate 5 -R acme/tools -C "$T/B"
eq "no settings: passes, records the head" "$rc:$(c 'no project PreToolUse hook for Bash'):$(rec)" "0:1:$SHA1"
eq "prints the merge line with the gated head" "$(c "^merge: gh pr merge 5 --merge --match-head-commit $SHA1 -R acme/tools$")" 1
reset; settings "$T/B/.claude/settings.json" "[{\"matcher\":\"Edit|Write\",\"hooks\":[$(hook a ok)]},{\"matcher\":\"BashX\",\"hooks\":[$(hook b ok)]}]"
gate 5 -C "$T/B"; eq "only non-matching matchers: no hook runs, passes" "$rc:$(ran):$(c 'no project PreToolUse hook'):$(rec)" "0::1:$SHA1"

# a passing hook: run in the main checkout with CLAUDE_PROJECT_DIR and a PreToolUse input for the plain merge call
reset; settings "$T/B/.claude/settings.json" "[{\"matcher\":\"Bash|Monitor\",\"hooks\":[$(hook a ok)]}]"
gate 5 -C "$T/B"
eq "passing hook: recorded, merge line" "$rc:$(ran):$(rec):$(c "^gate passed #5 at $SHA1 (1 hooks)"):$(c "^merge: gh pr merge 5 --merge --match-head-commit $SHA1 -R acme/tools$")" "0:a:$SHA1:1:1"
eq "hook env: CLAUDE_PROJECT_DIR and cwd are the main checkout" "$(cat "$T/env.a")" "$T/B|$T/B"
eq "hook input: PreToolUse, Bash, the plain merge call, cwd" \
  "$(jq -r '[.hook_event_name, .tool_name, .tool_input.command, .cwd, (.session_id | length > 0)] | join("|")' "$T/in.a")" \
  "PreToolUse|Bash|gh pr merge 5 --merge|$T/B|true"
# the PR worktree's settings are never read (a PR cannot change the gate it is gated by): -C on the worktree runs B's
settings "$T/Bwt/.claude/settings.json" "[{\"matcher\":\"Bash\",\"hooks\":[$(hook wt block2)]}]"
rm -f "$T/ran"; gate 5 -C "$T/Bwt"; eq "-C a worktree: the main checkout's hooks run, not the worktree's" "$rc:$(ran)" "0:a"
rm -f "$T/Bwt/.claude/settings.json"
# -R alone from inside a checkout of the repo
rm -f "$T/ran"; out=$(cd "$T/B" && bash "$DIR/merge-pr.sh" gate 5 -R acme/tools 2>&1); rc=$?; eq "-R alone inside the repo" "$rc:$(ran)" "0:a"

# matchers as Claude Code reads them, settings.local.json after settings.json, non-command hooks skipped
reset
settings "$T/B/.claude/settings.json" "[{\"hooks\":[$(hook none ok)]},{\"matcher\":\"\",\"hooks\":[$(hook empty ok)]},{\"matcher\":\"*\",\"hooks\":[$(hook star ok),{\"type\":\"prompt\",\"prompt\":\"x\"}]},{\"matcher\":\"Bash\",\"hooks\":[$(hook exact ok)]}]"
settings "$T/B/.claude/settings.local.json" "[{\"matcher\":\"Bash\",\"hooks\":[$(hook local ok)]}]"
gate 5 -C "$T/B"; eq "matchers absent, empty, * and exact; local file last; prompt hook skipped" "$rc:$(ran):$(c '(5 hooks)')" "0:none empty star exact local:1"

# blocking hooks: exit 2, any other non-zero, a JSON deny/ask/block/continue=false, unreadable JSON; the first block ends the run
for m in block2:'E2E failed: spec board' err1:'exited 1' deny:'no E2E pass' ask:'confirm' blockjson:'old style block' stop:'halt' badjson:'unreadable JSON'; do
  mode=${m%%:*}; why=${m#*:}
  reset; mkdir -p "$(dirname "$REC")"; echo "$SHA2" >"$REC" # an older record of the PR stays as it is
  settings "$T/B/.claude/settings.json" "[{\"matcher\":\"Bash\",\"hooks\":[$(hook a "$mode"),$(hook b ok)]}]"
  gate 5 -C "$T/B"
  eq "$mode blocks: exit 1, reason, second hook not run, older record kept" "$rc:$(c "^gate BLOCKED #5: .*h.sh a $mode: .*$why"):$(ran):$(rec)" "1:1:a:$SHA2"
done
for mode in allow text; do
  reset; settings "$T/B/.claude/settings.json" "[{\"matcher\":\"Bash\",\"hooks\":[$(hook a "$mode")]}]"
  gate 5 -C "$T/B"; eq "$mode passes" "$rc:$(rec)" "0:$SHA1"
done
eq "a hook's plain stdout is shown" "$(c 'Running E2E (cached per head)')" 1

# timeout: the hook and its children are killed, the gate blocks
reset; settings "$T/B/.claude/settings.json" "[{\"matcher\":\"Bash\",\"hooks\":[$(hook a slow 1)]}]"
s=$SECONDS; gate 5 -C "$T/B"; took=$((SECONDS - s))
eq "timeout blocks, no record" "$rc:$(c 'timed out after 1s'):$(rec)" "1:1:none"
alive=gone; kill -0 "$(cat "$T/child.pid" 2>/dev/null || echo 999999)" 2>/dev/null && alive=alive
eq "timeout: the hook's child process is gone, well before its 30 s" "$alive:$([ "$took" -lt 20 ] && echo fast || echo "slow ${took}s")" "gone:fast"

# the gate itself cancelled while a hook runs (#236): the hook's process group goes with it, nothing is recorded.
# cancel <signal> <pid|group>: gate 5 in a process group of its own (INT not ignored, as a background job would have it),
# a slow hook with a long timeout; the signal once the hook's child runs. Sets rc, crc (gate gone, hook child gone, record)
cancel() {
  local sig=$1 how=$2 g i gone=alive kid=alive
  reset; rm -f "$T/child.pid"; settings "$T/B/.claude/settings.json" "[{\"matcher\":\"Bash\",\"hooks\":[$(hook a slow 600)]}]"
  (cd "$T/home" && exec perl -e '$SIG{INT} = "DEFAULT"; setpgrp(0, 0); exec @ARGV' bash "$DIR/merge-pr.sh" gate 5 -C "$T/B") >"$T/gate.out" 2>&1 &
  g=$!
  for i in $(seq 1 50); do [ -s "$T/child.pid" ] && break; sleep 0.2; done
  if [ "$how" = group ]; then kill -"$sig" -- "-$g"; else kill -"$sig" "$g"; fi
  [ "$sig" = KILL ] && { wait "$g" 2>/dev/null; rc=$?; } # reaped at once, as Claude Code reaps its own child
  for i in $(seq 1 25); do kill -0 "$(cat "$T/child.pid")" 2>/dev/null || { kid=gone; break; }; sleep 0.2; done
  for i in $(seq 1 25); do kill -0 "$g" 2>/dev/null || { gone=gone; break; }; sleep 0.2; done
  [ "$sig" = KILL ] || { wait "$g" 2>/dev/null; rc=$?; }
  kill -KILL "$(cat "$T/child.pid")" 2>/dev/null
  crc="$gone:$kid:$(rec)"
}
cancel TERM pid; eq "gate TERM: gate ends non-zero, hook child gone, no record" "$([ "$rc" -ne 0 ] && echo nonzero):$crc" "nonzero:gone:gone:none"
eq "gate TERM: says it was cancelled" "$(grep -c '^gate CANCELLED #5' "$T/gate.out")" 1
cancel INT group; eq "gate INT to its group: gate ends non-zero, hook child gone, no record" "$([ "$rc" -ne 0 ] && echo nonzero):$crc" "nonzero:gone:gone:none"
cancel HUP pid; eq "gate HUP: gate ends non-zero, hook child gone, no record" "$([ "$rc" -ne 0 ] && echo nonzero):$crc" "nonzero:gone:gone:none"
cancel KILL pid; eq "gate KILL: the supervisor ends the hook group, no record" "$rc:$crc" "137:gone:gone:none"

# gh fails on the head re-read after the hooks (#236): a gh failure, never a moved head; nothing recorded
reset; settings "$T/B/.claude/settings.json" "[{\"matcher\":\"Bash\",\"hooks\":[$(hook a ghdown)]}]"
gate 5 -C "$T/B"; rm -f "$T/ghdown"
eq "re-read fails: gh pr view failed, not moved, no record" "$rc:$(c 'gh pr view 5 failed'):$(c 'moved'):$(rec)" "64:1:0:none"

# unreadable settings: fail closed, the file named
reset; printf '{"hooks": ' >"$T/B/.claude/settings.json"
gate 5 -C "$T/B"; eq "invalid settings.json blocks, names the file, no record" "$rc:$(c "settings.json"):$(c 'BLOCKED'):$(rec)" "1:1:1:none"

# the head moves while the gate runs: no record, run again
reset; settings "$T/B/.claude/settings.json" "[{\"matcher\":\"Bash\",\"hooks\":[$(hook a move)]}]"
gate 5 -C "$T/B"; eq "head moved during the gate: exit 1, no record" "$rc:$(c "moved during the gate ($SHA1 -> $SHA2)"):$(rec)" "1:1:none"

# reruns: same head rewrites the same record; a new head replaces it
reset; settings "$T/B/.claude/settings.json" "[{\"matcher\":\"Bash\",\"hooks\":[$(hook a ok)]}]"
gate 5 -C "$T/B"; gate 5 -C "$T/B"; eq "rerun on the same head" "$rc:$(rec)" "0:$SHA1"
echo "$SHA2" >"$T/head"; gate 5 -C "$T/B"; eq "rerun after the head moved records the new head" "$rc:$(rec)" "0:$SHA2"

# the record path: lower-case slug, $WF_GATE_DIR
eq "wf_gate_record lower-cases the slug" "$(. "$DIR/lib.sh"; wf_gate_record Acme/Tools 7)" "$WF_GATE_DIR/acme/tools/7"

fx_done merge-pr-gate
