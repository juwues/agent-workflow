#!/usr/bin/env bash
# Print a complete task spec for one issue and stage, from task-template.md: for an Orca worker (aw-coordinate
# section 4) or, with --runner subagent, the brief of a Claude Code subagent (subagent-mode.md).
#
#   spec.sh <lead|sprint|harden|design|review|delta-review|device-check|fix> <issue> --ledger <run ledger dir>
#           [--runner <orca|subagent>: default orca; subagent = a brief for a Claude Code subagent (subagent-mode.md), needs --branch]
#           [--tier <text>] [--model <alias>: default the settings' WF_MODEL_STRONG for review and delta-review, else WF_MODEL_DEFAULT] [--branch <b>] [--pr <n>] [--wt <path>] [--extra <file>] [--batch <n,m,...>: lead and sprint only, the other issues of a batch] [--no-port] [--interactive]
#           [--repo <owner/name>: the issue's repo when it is not the run repo (a cross-repo issue); default the run repo]
#           [--helper: review and delta-review only, needs --wt: the brief of a reviewer helper a lead starts itself (Orca worker or subagent
#            of the lead, in the lead's worktree, reporting to the lead); reserves no port] [--port <p>: use the lead's port, reserve nothing]
#           device-check = the device-check helper a lead starts when `device-check.sh due <pr>` says so (#231): needs --helper,
#           --wt and --pr and the project's WF_DEVICE_SKILL; the default model is WF_MODEL_DEFAULT, and it reserves a port of
#           its own (`<port> #<n> device-check`: the reviewer helper may hold the lead's) unless --port or --no-port
#           sprint = a sprint build of <issue> into the integration branch; harden = the hardening run of sprint tracker <issue>,
#           needs --branch <the integration branch> (reference/sprint.md)
#   spec.sh release-port <port> --ledger <dir>     drop a reservation when its worker settled, with the ports swapped from it (the dir must exist; says so on stderr when the port was not reserved there)
#   spec.sh swap-port <port> --ledger <dir>        a worker's reserved <port> is held by a process outside its worktree (a listener that came up
#                                                  after assignment): reserve the next free port under the same tag (`swap-of <first port>`) and print
#                                                  it; the old line stays (its holder keeps it). Exit 3 no free port, 64 not reserved there.
#
# Assigns the first port in the project's WF_PORTS (.claude/issue-workflow.sh) that is neither listening nor
# reserved in <ledger>/ports, records it there ("<port> #<n> <stage>") and ends the spec with `PORT=<port>`.
# Pass --no-port only for stages that start no dev server (delta-review, or a review of a PR with no UI or layout change); a review of a UI or page-layout PR keeps its port so the reviewer can render findings.
# Reserve, swap and release run under one lock (<ledger>/ports.lock), so parallel settles and starts keep the file right.
# Exit: 3 no free port, 64 usage.
set -uo pipefail
DIR=$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
# shellcheck source=../../bin/lib.sh
BIN="$DIR/../../bin" # the shared scripts (lib.sh, decide.sh, proto-serve.sh)
. "$BIN/lib.sh"
die() { echo "spec.sh: $*" >&2; exit 64; }

stage=${1:-}; n=${2:-}
[ -n "$stage" ] && [ -n "$n" ] || { sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'; exit 64; }
shift 2
tier="Standard - default"; model=""; branch=""; pr=""; wt=""; ledger=""; extra=(); want_port=1; interactive=0; batch=""; runner=orca; helper=0; given_port=""; repo_arg=""; no_port=0
while [ $# -gt 0 ]; do
  case "$1" in --no-port|--interactive|--helper) ;; --*) case "${2-}" in ""|--*) die "$1 needs a value, got '${2-}' (an empty unquoted variable is dropped by zsh)" ;; esac ;; esac
  case "$1" in
    --tier) tier=${2:?}; shift 2 ;;
    --model) model=${2:?}; shift 2 ;;
    --branch) branch=${2:?}; shift 2 ;;
    --pr) pr=${2:?}; shift 2 ;;
    --wt) wt=${2:?}; shift 2 ;;
    --ledger) ledger=${2:?}; shift 2 ;;
    --extra) [ -r "$2" ] || die "--extra file not readable: $2 (a spec without its notes would go out silently)"; extra+=("$2"); shift 2 ;;
    --batch) batch=${2:?}; shift 2 ;;
    --runner) runner=${2:?}; shift 2 ;;
    --no-port) want_port=0; no_port=1; shift ;;
    --helper) helper=1; want_port=0; shift ;;
    --port) given_port=${2:?}; shift 2 ;;
    --repo) repo_arg=${2:?}; shift 2 ;;
    --interactive) interactive=1; shift ;;
    *) die "unknown flag $1" ;;
  esac
done
[ -n "$ledger" ] || die "--ledger <run ledger dir> is required (ledger.sh dir <run_id>)"
# a release never creates the ledger: a wrong or relative --ledger (the caller's cwd is another repo) would free nothing in a stray dir
case "$stage" in release-port|swap-port) [ -d "$ledger" ] || die "$stage: ledger dir $ledger does not exist (pass the run's absolute ledger path)"
  case "$n" in *[!0-9]*) die "$stage: not a port: $n" ;; esac ;; esac
mkdir -p "$ledger"; touch "$ledger/ports"
# absolute: a worker in a worktree has .git as a file, so a relative .git/agent-ledgers path breaks there
ledger=$(cd "$ledger" && pwd -P)

# Every read-modify-write of <ledger>/ports runs under one lock (#146): a coordinator settles several workers in one turn,
# and parallel releases (shared tmp, last mv wins) left stale entries; parallel reserves could pick the same port.
# The lock is a file holding its owner's pid, created with the shell's own noclobber (an O_EXCL create: atomic, no external
# tool; Ubuntu 26.04 ships uutils' mkdir, which is not atomic: two of four racing `mkdir d` can both succeed). A dead
# holder's lock is removed by one waiter at a time, under a second guard file (ports.lock.take) created the same way: only
# the guard holder removes a lock, so a live holder's lock is never taken away, and a dead lock stays in place until it is
# removed. After ~10 s (WF_LOCK_TRIES x 0.1 s) a waiter goes on without the lock, warns, and never removes it.
LOCK="$ledger/ports.lock"; HELD=0; PTMP=""
ports_cleanup() { [ -z "$PTMP" ] || rm -f "$PTMP"; [ $HELD = 0 ] || rm -f "$LOCK"; }
trap ports_cleanup EXIT
create_excl() { local rc; set -C; { echo $$ >"$1"; } 2>/dev/null; rc=$?; set +C; return $rc; } # fails when $1 exists
lock_ports() {
  local i=0 pid
  while ! create_excl "$LOCK"; do
    pid=$(cat "$LOCK" 2>/dev/null)
    if [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null && create_excl "$LOCK.take"; then
      [ "$(cat "$LOCK" 2>/dev/null)" != "$pid" ] || rm -f "$LOCK"
      rm -f "$LOCK.take"; continue
    fi
    i=$((i + 1))
    if [ $i -gt "${WF_LOCK_TRIES:-100}" ]; then echo "spec.sh: ports lock $LOCK still held after $((i / 10)) s: going on without it" >&2; return 0; fi
    sleep 0.1
  done
  HELD=1
}
unlock_ports() { [ $HELD = 0 ] || rm -f "$LOCK"; HELD=0; }

if [ "$stage" = release-port ]; then
  lock_ports
  PTMP=$(mktemp "$ledger/ports.XXXXXX")
  if grep -q "^$n " "$ledger/ports"; then # the port and the ports swapped from it (swap-port, #177)
    # NF >= 2 first: `$(NF - 1)` on a blank line aborts awk, and a partial file must never replace the ledger
    if awk -v p="$n" '$1 != p && !(NF >= 2 && $(NF - 1) == "swap-of" && $NF == p)' "$ledger/ports" >"$PTMP"; then
      mv "$PTMP" "$ledger/ports"; PTMP=""; echo "freed: $n"
    else echo "spec.sh: release-port: could not rewrite $ledger/ports (nothing freed)" >&2; fi
  else
    echo "spec.sh: release-port: no reservation for port $n in $ledger/ports (nothing freed)" >&2
  fi
  unlock_ports; exit 0
fi
free_ports() { # the ports of WF_PORTS nothing listens on (slow probes: run outside the lock)
  local lo=${WF_PORTS%-*} hi=${WF_PORTS#*-} p
  for ((p = lo; p <= hi; p++)); do lsof -ti "tcp:$p" -sTCP:LISTEN >/dev/null 2>&1 || echo "$p"; done
}
if [ "$stage" = swap-port ]; then # a reserved port a foreign process took after assignment: never stop it, take a fresh one
  grep -q "^$n " "$ledger/ports" || die "swap-port: no reservation for port $n in $ledger/ports (nothing changed)"
  wf_load; free=$(free_ports)
  lock_ports
  line=$(grep "^$n " "$ledger/ports" | head -1)
  [ -n "$line" ] || { unlock_ports; die "swap-port: no reservation for port $n in $ledger/ports (nothing changed)"; }
  case "$line" in *" swap-of "*) root=${line##* swap-of }; tag=${line#* }; tag=${tag% swap-of *} ;; *) root=$n; tag=${line#* } ;; esac
  for p in $free; do grep -q "^$p " "$ledger/ports" && continue; port=$p; break; done
  [ -n "${port:-}" ] || { unlock_ports; echo "spec.sh: swap-port: no free port in $WF_PORTS (reservations: $ledger/ports)" >&2; exit 3; }
  echo "$port $tag swap-of $root" >>"$ledger/ports"
  unlock_ports; echo "$port"; exit 0
fi
case "$stage" in lead|sprint|harden|design|review|delta-review|device-check|fix) ;; *) die "unknown stage '$stage'" ;; esac
[ -z "$batch" ] || case "$stage" in lead|sprint) ;; *) die "--batch is for the lead and sprint stages only" ;; esac
[ "$stage" != harden ] || [ -n "$branch" ] || die "harden needs --branch <the integration branch> (the profile's \"Sprint\")"
phrases=$runner
if [ $helper = 1 ]; then
  case "$stage" in review|delta-review|device-check) ;; *) die "--helper is for review, delta-review and device-check only (a lead fixes its own findings)" ;; esac
  [ -n "$wt" ] || die "--helper needs --wt <the lead's worktree>"
  case "$runner" in orca) ;; subagent) phrases=helper ;; *) die "unknown runner '$runner' (orca | subagent)" ;; esac
else
[ "$stage" != device-check ] || die "device-check is a lead's helper: pass --helper --wt <the lead's worktree> --pr <pr>"
case "$runner" in orca) ;; subagent) [ -n "$branch" ] || die "--runner subagent needs --branch <branch> (wt.sh init puts it into the subagent's worktree)" ;; *) die "unknown runner '$runner' (orca | subagent)" ;; esac
fi
if [ -n "$given_port" ]; then
  case "$given_port" in *[!0-9]*) die "--port needs a number, got '$given_port'" ;; esac
  want_port=0
fi
[ "$stage" != device-check ] || [ -n "$pr" ] || die "device-check needs --pr <pr>"
[ "$stage" != device-check ] || [ $no_port = 1 ] || [ -n "$given_port" ] || want_port=1 # its own port: the reviewer helper may run on the lead's
grep -q "<!-- stage:$stage -->" "$DIR/task-template.md" || die "no template block for $stage"

wf_load
[ "$stage" != device-check ] || [ -n "$WF_DEVICE_SKILL" ] || die "device-check: WF_DEVICE_SKILL is empty (the project names no device skill; .claude/issue-workflow.sh)"
if [ -z "$model" ]; then case $stage in review|delta-review) model=$WF_MODEL_STRONG ;; *) model=$WF_MODEL_DEFAULT ;; esac; fi
port=$given_port
if [ "$want_port" = 1 ]; then
  free=$(free_ports) # the slow probes run outside the lock; the lock covers only check and append
  lock_ports
  for p in $free; do
    grep -q "^$p " "$ledger/ports" && continue
    port=$p; break
  done
  [ -n "$port" ] || { echo "spec.sh: no free port in $WF_PORTS (reservations: $ledger/ports)" >&2; exit 3; }
  echo "$port #$n $stage" >>"$ledger/ports"
  unlock_ports
fi

proto=""
if [ "$stage" = design ]; then # the preview port the coordinator serves the proto worktree on until the issue leaves Design
  proto=$(bash "$BIN/proto-serve.sh" port "$n") || { proto=""; echo "spec.sh: no free preview port in $WF_PROTO_PORTS: the worker links its own dev server" >&2; }
fi
if [ -z "$branch" ]; then
  case "$stage" in
    design) branch="proto/$n-<slug>" ;;
    *) branch="the profile's branch name for #$n (e.g. fix/$n-<slug>)" ;;
  esac
fi
# decide.sh gets the repo from WF_REPO, so a worker running it from /tmp or a scratch dir still posts to the right issue
# from the ledger dir (inside the run repo's .git), not the caller's cwd: a cwd in the skill dir read agent-workflow's origin
repo=$repo_arg
[ -n "$repo" ] || repo=$(cd "$ledger" && wf_repo_slug 2>/dev/null) || repo=$(wf_repo_slug) || repo=""
title=$(gh issue view "$n" ${repo:+-R "$repo"} --json title -q .title 2>/dev/null) || title="(title unavailable)"
decide="~/.claude/agent-workflow/bin/decide.sh"
repoarg=""; [ -z "$repo_arg" ] || repoarg=" --repo $repo_arg" # the helper briefs of a cross-repo issue carry it on
[ -z "$repo" ] || decide="WF_REPO=$repo $decide"
if [ $interactive = 1 ]; then
  if [ "$runner" = subagent ]; then
    questions='Interactive issue: every open choice for the user (Specify approaches with your recommendation, any open question) becomes a decision request, one-way or not: park on it, the coordinator asks the user at once.'
  else
  questions='Interactive issue: put every question for the user (Specify approaches with your recommendation, any open choice) through the preamble'"'"'s `ask` and use the reply; the coordinator relays it to the user. One-way choices still park.'
  fi
else
  questions="No questions to the user."
fi

TITLE=$title N=$n STAGE=$stage TIER=$tier MODEL=$model BRANCH=$branch PR=${pr:-"(see issue)"} WT=${wt:-"(this worktree)"} \
PROTO_PORT=${proto:-none} MODEL_STRONG=$WF_MODEL_STRONG MODEL_DEFAULT=$WF_MODEL_DEFAULT DEVICE_SKILL=$WF_DEVICE_SKILL MODEL_FAST=$WF_MODEL_FAST PORT=${port:-"(none: no dev server for this stage)"} LEDGER=$ledger BINDIR="~/.claude/agent-workflow/bin" DECIDE="$decide" \
REPOARG=$repoarg QUESTIONS=$questions STAGEKEY=$stage RUNNER=$runner PHRASES=$phrases SKILLDIR="~/.claude/skills/aw-coordinate" python3 -I -c '
import os, re, sys
t = open(sys.argv[1], encoding="utf-8").read()
def block(name):
    m = re.search(r"<!-- %s -->\n(.*?)<!-- /%s -->" % (re.escape(name), name.split(":")[0]), t, re.S)
    return m.group(1)
out = block("common") + block("stage:" + os.environ["STAGEKEY"])
# shared parts: `{{part:<name>}}` takes the part'"'"'s text; the markers around a part never reach a spec
out = re.sub(r"\{\{part:([a-z]+)\}\}\n", lambda m: block("part:" + m.group(1)), out)
out = re.sub(r"<!-- /?part(:[a-z]+)? -->\n", "", out)
# the phrases of the runner (KEY=text lines) fill their placeholders first; they may hold placeholders themselves
phrases = dict(l.split("=", 1) for l in block("phrases:" + os.environ["PHRASES"]).splitlines() if "=" in l)
phrases["SP"] = " "  # a trailing space in a phrase, kept visible in the template
# a phrase is the template'"'"'s own text and may hold placeholders (up to 3 levels); a value from the environment (an issue
# title) is final: a `{{X}}` in it stays as written
def expand(text, depth=0):
    def fill(m):
        k = m.group(1)
        if k in phrases and depth < 3: return expand(phrases[k], depth + 1)
        return phrases[k] if k in phrases else os.environ.get(k, m.group(0))
    return re.sub(r"\{\{([A-Z_]+)\}\}", fill, text)
out = expand(out)
sys.stdout.write(out)
' "$DIR/task-template.md"
if [ $helper = 1 ] && [ "$runner" = orca ]; then
  echo "HELPER: the lead of #$n started you in its worktree $wt; your preamble's coordinator is that lead and your worker_done goes to it. Never switch, rename or reset the branch there."
fi
if [ -n "$batch" ]; then
  b=$(printf "%s" "$batch" | tr ',' ' ' | sed 's/[^0-9 ]//g; s/ \{1,\}/, #/g; s/^/#/')
  who=lead; [ "$stage" = lead ] || who="$stage worker"
  echo "BATCH: this $who owns #$n and also $b, one branch, one PR with a \`Closes\` line for each. Run every step above for each issue in turn (Specify if needed, Build); done only when the PR closes all of them. Skipping one is a failed task."
fi
# an array: a path with a space (Orca chat-scratch lives under "Application Support") must stay one file
[ ${#extra[@]} -gt 0 ] && { echo "Notes:"; for x in "${extra[@]}"; do cat "$x"; echo; done; }
[ -n "$port" ] && echo "PORT=$port"
exit 0
