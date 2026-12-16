#!/usr/bin/env bash
# Decision inbox on GitHub issues: one-way questions park their issue (label `needs-decision`) instead of
# blocking a worker; two-way decisions are recorded (label `agent-decided`) and never block. The user answers
# by commenting on the issue, any time; the coordinator sweeps with `status` and batches pings with `digest`.
#
#   decide.sh request <n> <file>   post a decision request and park (also logs `parked D<k>: <question>`). <file>: line 1 the question in plain words, then
#                                  optional `Preview: <url>` (the digest shows it) and `Overview: <link to the round
#                                  or options comment>`, then one line per question:
#                                  `1 Shell: A (back on top, today) · B ★ (footer bar) · C (top stepper)`
#                                  (1 to 3 keywords in brackets, ★ = recommended). The legend, the answer template
#                                  and the lines a board client reads (docs/contract.md) are written from these. No options to pick from: a
#                                  line `Open question: <what kind of answer>` instead. Format: docs/decision-format.md
#   decide.sh record  <n> <file>   post a decision the agent made (chosen, alternatives, why, cost to switch)
#   decide.sh answer  <n> <text> [D<k>]   post an answer the user gave elsewhere (chat) as the issue's answer
#   decide.sh resolve <n> <text> [D<k>]   unpark: drop `needs-decision`, post "Resumed"; a served prototype stays up
#                                  (proto-serve.sh prune stops it once the issue leaves Design); an `on-hold` issue takes no answer:
#                                  `held  #<n>: label on-hold`, exit 2, nothing written (`status` lists it as `held`); prints `<text>` spelled out
#                                  (`1 Shell: B (footer bar) · …`) when it reads as `ok`, the answer block or `1B 2A`
#   decide.sh resume  <n>          a stage's Resume step (reference/decisions.md): reads the one issue and prints
#                                  `held  #<n>: label on-hold` (the issue is on hold: exit 2, nothing written, whatever
#                                  its requests say), or `closed  #<n>` (the issue is closed: exit 2, nothing written), or `none` (no open request; exit 0, nothing written), or a `waiting  #<n> D<k> …`
#                                  line per unanswered request (exit 2, nothing written, also when another request
#                                  of the issue is answered), or, answered, what `resolve` prints per request, then
#                                  `log: <path>` and the last 20 coordination-log entries (exit 0). Idempotent: a
#                                  second run prints `none`, followed by the same log lines while `resumed` is
#                                  the log's last entry. The answer is passed on as one line, up to 20000 chars
#                                  (the log keeps 1000); a cut is marked (`status` shows 1000 and marks its cut the same way)
#   decide.sh followup <n> <m> [D<k>]     note that change request on #n became issue #m
#                                  (answer/resolve/followup act on the newest decision unless D<k> is given: pass the
#                                  id `status` printed, an older decision can be the one that was answered or challenged)
#   decide.sh note    <n> <text|file>   any other agent comment a human reads (the closing summary): marked, so never read as the user's
#   decide.sh log     <n> <text>   agent-to-agent coordination (stage start, progress, PR link, fix round, resume text):
#                                  appended to the issue's coordination log, never posted on the issue
#   decide.sh log --path <n> | --rm <n> | --prune
#                                  the log file's path; delete one issue's log; delete the logs of closed issues
#   decide.sh check   <file>       comment cap: visible text (outside <details>, comments, images) at most
#                                  $WF_COMMENT_CAP chars (1500), no visible line over 400; and the overview shape of a
#                                  round or options note (one `### <n>. <label>:` section per question with its option
#                                  table, ★ and image; one <details> at the end). request/record and guard.sh run it
#   decide.sh status               answered / waiting requests (an answer that reads as choices gets a second line
#                                  `reads as: …`), change requests on agent-decided issues
#   decide.sh digest [--due FILE] [--idle] [--cap SEC]
#                                  bundled list of waiting requests. With --due: print and exit 0 only when the
#                                  run is idle (--idle) or the oldest request not yet listed in FILE is older
#                                  than --cap (default: the settings' WF_DIGEST_CAP, 2h); then add the listed ids to FILE. Else exit 1.
#
# The repo is $WF_REPO (owner/repo) when set, else the current checkout's origin; with neither, every subcommand
# but `check` exits 64 before writing anything (a worker in /tmp must not post to a guessed repo, or to none).
# Agents comment with the user's GitHub account, so authorship cannot tell an answer from an agent comment.
# Every comment this script writes carries a `<!-- decision-<kind> D<k> -->` marker; any later comment without
# one counts as the user's, and belongs to the decision it names (`Decision D<k>: …` or `D<k>: …`, see `scan`) else to the nearest earlier
# marker (a note's replies are dropped). Hence: agents comment on an issue with decisions only through this script (`note`).
# GitHub's label filter lags a few seconds behind `gh issue edit --add-label`; sweeps run minutes apart.
# The issue thread is for the human: what was decided and what waits on them. Coordination between agents goes to
# the coordination log, $WF_ISSUE_LOG_DIR (default ~/.claude/issue-logs)/<owner>/<repo>/<n>.md, outside the work
# tree; a fresh worker reads it, Tandem may show it, and `merge-pr.sh after` deletes it.
set -euo pipefail
DIR=$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
# shellcheck source=lib.sh
. "$DIR/lib.sh"
wf_load # the comment cap and the issue-log dir may come from the settings files (an exported value wins)

die() { echo "decide.sh: $*" >&2; exit 64; }

labels() {
  gh label create needs-decision --force --color D93F0B --description "Parked: waits for a user decision" >/dev/null
  gh label create agent-decided --force --color FBCA04 --description "Has agent decisions the user has not reviewed" >/dev/null
}

comments() { gh issue view "$1" --json comments --jq '.comments'; }

decision_id() { # <issue> [D<k>]: the id a write command targets (number only); default the newest, a given one must exist
  local id
  case "${2:-}" in
    "") id=$(last_id "$1"); [ "$id" -ge 1 ] || die "issue $1 has no decision request or record" ;;
    D[0-9]*[!0-9]*|D) die "not a decision id: $2" ;;
    D[0-9]*) id=${2#D}
      comments "$1" | jq -e --arg re "<!-- decision-(request|record) D$id -->" 'any(.[]; .body | test($re))' >/dev/null \
        || die "issue $1 has no decision $2" ;;
    *) die "not a decision id: $2" ;;
  esac
  echo "$id"
}

last_id() { # the highest D<k> of a request/record comment (0: none)
  comments "$1" | jq -r '[.[].body | scan("<!-- decision-(?:request|record) D([0-9]+) -->") | .[0] | tonumber] | (max // 0)'
}

next_id() { # a new decision's number: above the comments' and the issue body's `## Decisions` (D1-D5 from specify)
  local c b
  c=$(last_id "$1")
  b=$(gh issue view "$1" --json body --jq '.body') || die "cannot read issue $1"
  b=$(printf '%s' "$b" | python3 -I -c '
import re, sys
t = sys.stdin.read()
m = re.search(r"(?ms)^##\s+Decisions\b.*?(?=^##\s|\Z)", t)
print(max([int(k) for k in re.findall(r"(?m)^\s*(?:[-*+]\s+|#+\s+|\|\s*)?\**D(\d+)\b", m.group(0))] or [0]) if m else 0)')
  echo $(( (c > b ? c : b) + 1 ))
}

post() { gh issue comment "$1" --body-file "$2" >/dev/null; } # <n> <body file>

# Visible text: what a reader sees before expanding anything. Prints "<chars> <longest line>".
visible() {
  python3 -I -c '
import re, sys
t = open(sys.argv[1], encoding="utf-8").read()
t = re.sub(r"(?is)<details>.*?</details>", "", t)
t = re.sub(r"(?s)<!--.*?-->", "", t)
t = re.sub(r"!\[[^\]]*\]\([^)]*\)|<img[^>]*>", "", t)
t = re.sub(r"https?://\S+", "<url>", t)
lines = [l.strip() for l in t.splitlines() if l.strip()]
print(sum(len(l) for l in lines), max([len(l) for l in lines] or [0]))' "$1"
}

check() { # <file>: exit 65 with the reason when the comment is too long for a human to scan
  local cap=${WF_COMMENT_CAP:-1500} chars longest
  read -r chars longest < <(visible "$1")
  [ "$chars" -le "$cap" ] || { echo "decide.sh check: $chars visible chars, cap $cap. Keep the headline, options and recommendation; fold the rest into <details><summary>Details</summary> … </details>, or move coordination to 'decide.sh log'." >&2; return 65; }
  [ "$longest" -le 400 ] || { echo "decide.sh check: a visible line has $longest chars (max 400). Break it into a list or short paragraphs." >&2; return 65; }
  # GitHub ends an HTML block only at a blank line: text right after </details> (a "### b:" heading) renders raw.
  local glued
  glued=$(python3 -I -c '
import sys
lines = open(sys.argv[1], encoding="utf-8").read().splitlines()
for i, l in enumerate(lines[:-1], 1):
    if l.rstrip().endswith("</details>") and lines[i].strip():
        print(i); break' "$1")
  [ -z "$glued" ] || { echo "decide.sh check: line $glued ends with </details> and the next line is not blank, so GitHub renders the following Markdown (headings, lists) as raw text. Add a blank line after </details>." >&2; return 65; }
  python3 -I "$DIR/decision_format.py" check "$1" || return 65
}

# The answer spelled out against a request's `<!-- choices … -->` lines; empty when it cannot be read as choices.
reads_as() { python3 -I "$DIR/decision_format.py" read "$1" "$2" 2>/dev/null || true; } # <request body | choices> <answer>

need_repo() { # sets REPO; loud, before any write, when there is none. WF_REPO also pins every gh call (GH_REPO)
  REPO=$(wf_repo_slug) || REPO=""
  [[ $REPO =~ ^[A-Za-z0-9_-][A-Za-z0-9_.-]*/[A-Za-z0-9_.-]+$ && $REPO != */. && $REPO != */.. ]] \
    || die "cannot tell which repo this is (got '${REPO:-none}'): not in a checkout with a GitHub origin, and WF_REPO is unset or not owner/repo. Run it inside the checkout, or set WF_REPO=<owner/repo>. Nothing was written."
  [ -z "${WF_REPO:-}" ] || export GH_REPO=$REPO # unset: gh keeps its own (fork-aware) resolution, as before
}

log_dir() { echo "${WF_ISSUE_LOG_DIR:-$HOME/.claude/issue-logs}/$REPO"; }

# Per decision (D<k> with a request or record marker): its last marker and the unmarked comments it owns after it.
# An unmarked comment owns to D<k> when its first text starts `Decision D<k>:` or `D<k>:` and a request/record D<k> is
# earlier in the thread (Tandem writes `Decision D<k>:` on every reply, so a challenge to D2 stays D2's while a later request D3 is
# open); any other unmarked comment owns to the nearest earlier marked comment, a note included: a note has no
# decision, so a reply to it (`rec D1, note look, "y"`) belongs to none and is dropped, exactly as Tandem reads it.
# Output (US-separated, \x1f: a tab IFS would collapse an empty answer field and shift the preview into it): number, url, last kind, id, question, age seconds, answer text (newlines flattened), preview link, the request's choices lines (\x1e-joined)
# An empty <label> scans the 100 most recently updated issues of that state (an answer updates its issue).
scan() { # <label|""> <state>
  local f=(--label "$1"); [ -n "$1" ] || f=(--search "sort:updated-desc")
  gh issue list "${f[@]}" --state "$2" --limit 100 --json number,url,comments | rows
}
# <issue>: the same rows for one issue, the answer in full (a stage acts on it; `status` and `digest` only show it)
scan_one() { printf '%s' "$2" | jq -s . | rows 20000; } # <issue> <its JSON: number, url, comments>
rows() { # [<answer cap, chars>]; stdin: a JSON array of issues (number, url, comments)
  jq -r --argjson cap "${1:-1000}" '
    def owner($cs; $e):
      ($e.pre) as $p
      | if $p != null and ([$cs[] | select(.key < $e.key and .c != null and (.c.kind == "request" or .c.kind == "record") and .c.id == $p)] | length) > 0
        then $p
        else ([$cs[] | select(.key < $e.key and .any)] | last | .c.id // null) end;
    .[] | . as $i
    | ([.comments | to_entries[] | . as $e
        | {key: $e.key, v: $e.value,
           any: ($e.value.body | test("<!-- decision-")),
           c: (if ($e.value.body | test("<!-- decision-(?!note)")) then ($e.value.body | capture("<!-- decision-(?<kind>[a-z]+) D(?<id>[0-9]+) -->")? // null) else null end),
           pre: (($e.value.body | capture("\\A\\s*(?:Decision\\s+)?D(?<n>[0-9]+):")? | .n) // null)}]) as $cs
    | ([$cs[] | select(.any | not) | . + {own: owner($cs; .)}]) as $un
    | ([$cs[] | select(.c != null and (.c.kind == "request" or .c.kind == "record")) | .c.id] | reduce .[] as $x ([]; if index($x) then . else . + [$x] end)) as $ids
    | $ids[] | . as $id
    | ([$cs[] | select(.c != null and .c.id == $id)]) as $ms
    | ($ms | last) as $m
    | ([$ms[] | select(.c.kind == "request" or .c.kind == "record")] | last) as $q
    | ([$un[] | select(.own == $id and .key > $m.key) | .v.body]) as $after
    | [$i.number, $i.url,
       (if $m.c.kind == "answer" then "answered" else $m.c.kind end), "D\($id)",
       ($q.v.body | split("\n") | map(select(test("^(<!--|###|$)") | not)) | first // "-" | .[0:120]),
       (now - ($q.v.createdAt | fromdateiso8601) | floor),
       ((if $m.c.kind == "answer" then [$m.v.body | split("\n")[1:] | join(" ") | sub("^Answer from the user \\(via the coordinator\\): "; "")] else [] end) + $after
        | join(" / ") | gsub("\\s+"; " ") | if length > $cap then .[0:$cap] + " … (cut: the full answer is the comment on the issue)" else . end),
       ($q.v.body | split("\n") | map(select(test("^Preview: "))) | first // "" | sub("^Preview: "; "")),
       ([$q.v.body | scan("<!-- choices (.*?) -->") | .[0]] | join("\u001e"))]
    | map(tostring | gsub("\u001f"; " ")) | join("\u001f")'
}

# Unresolved requests: labeled issues first, then recently updated ones, so a request whose `needs-decision` label was
# dropped by hand (or lags) still shows up; one row per issue and decision.
pending() { { scan needs-decision open; scan "" open; } | awk -F'\037' '!seen[$1, $4]++'; }

# on hold (docs/contract.md, reference/decisions.md "Hold"): `resolve` and `resume` take no answer while the label is on
# exit 0 held, 1 not held, 2 the labels could not be read (a failed read is not "not held")
held_issue() {
  local v; v=$(gh issue view "$1" --json number,url,comments,labels) || return 2
  local r=0; printf '%s' "$v" | jq -e --arg l "$WF_STOP_LABEL" 'any(.labels[]?; .name == $l)' >/dev/null || r=$?
  [ "$r" -le 1 ] || return 2 # jq failed on what gh printed (not JSON): unreadable too
  return "$r"
}
held_list() { gh issue list --label "$WF_STOP_LABEL" --state open --limit 100 --json number --jq '.[].number'; }

age() { local s=$1; if [ "$s" -ge 3600 ]; then echo "$((s / 3600))h"; else echo "$((s / 60))m"; fi; }

cmd=${1:-}; shift || true
case "$cmd" in request|record|answer|resolve|resume|followup|note|log|status|digest) need_repo ;; esac
case "$cmd" in
  request|record)
    [ $# -eq 2 ] && [ -s "$2" ] || die "usage: $cmd <issue> <file>"
    labels; id=$(next_id "$1"); tmp=$(mktemp)
    if [ "$cmd" = request ]; then
      python3 -I "$DIR/decision_format.py" request "$2" "D$id" >"$tmp" || { rm -f "$tmp"; exit 65; }
      check "$tmp" || { rm -f "$tmp"; exit 65; }
      post "$1" "$tmp"; gh issue edit "$1" --add-label needs-decision >/dev/null
      # where the stage stopped, for the run that resumes it (`resume` prints the log tail)
      "$0" log "$1" "parked D$id: $(sed -n 1p "$2")" || echo "decide.sh: coordination log not written" >&2
    else
      { echo "<!-- decision-record D$id -->"; echo "### Agent decision (D$id): not blocking"; echo; cat "$2"; echo
        echo "---"; echo "To change it, comment here, starting with \`Decision D$id:\` so it reaches this decision and not a later one. To accept, remove the \`agent-decided\` label."; } >"$tmp"
      check "$tmp" || { rm -f "$tmp"; exit 65; }
      post "$1" "$tmp"; gh issue edit "$1" --add-label agent-decided >/dev/null
    fi
    rm -f "$tmp"; echo "D$id"
    [ "$cmd" != record ] || echo "decide.sh: write the issue body entry under D$id (a body entry made first and numbered by hand drifts from this comment)" >&2
    ;;
  answer|resolve)
    [ $# -eq 2 ] || [ $# -eq 3 ] || die "usage: $cmd <issue> <text> [D<k>]"
    id=$(decision_id "$1" "${3:-}"); tmp=$(mktemp)
    if [ "$cmd" = resolve ]; then
      held=0; held_issue "$1" || held=$?
      if [ "$held" = 0 ]; then
        rm -f "$tmp"; echo "held  #$1: label $WF_STOP_LABEL"
        echo "Remove the label to go on. The answer is not taken while it holds; nothing was changed."; exit 2
      elif [ "$held" = 2 ]; then
        rm -f "$tmp"; echo "decide.sh: cannot read the labels of #$1, so whether it is on hold is unknown. Nothing was changed; run it again." >&2; exit 1
      fi
    fi
    if [ "$cmd" = answer ]; then
      printf '<!-- decision-answer D%s -->\nAnswer from the user (via the coordinator): %s\n' "$id" "$2" >"$tmp"
      post "$1" "$tmp"
    else
      req=$(comments "$1" | jq -r --arg re "<!-- decision-request D$id -->" '[.[].body | select(test($re))] | last // ""')
      spelled=$(reads_as "$req" "$2"); with=$2; [ -z "$spelled" ] || with="$spelled (answer: $2)"
      printf '<!-- decision-resolved D%s -->\nResumed (D%s)%s\n' "$id" "$id" "${spelled:+ with: $spelled}." >"$tmp"
      # the log first: `resume` finds a taken answer there when a later step of this one, or the run after it, fails.
      # One screen of it is enough for the log (every later reader gets the entry); stdout carries the whole text.
      # (jq counts characters in any locale; bash's ${#x} counts bytes under LC_ALL=C)
      short=$(printf '%s' "$with" | jq -Rrs 'if length > 1000 then .[0:1000] + " … (cut: the full answer is the comment on the issue)" else . end')
      "$0" log "$1" "resumed D$id with: $short" || echo "decide.sh: coordination log not written" >&2
      post "$1" "$tmp"; gh issue edit "$1" --remove-label needs-decision >/dev/null
      echo "resumed D$id with: $with"
      # a served prototype stays up: the owner looks at it while the next round runs; `proto-serve.sh prune` stops it once
      # the issue leaves Design or closes (#177)
    fi
    rm -f "$tmp"
    ;;
  resume)
    [ $# -eq 1 ] || die "usage: resume <issue>"
    case "$1" in *[!0-9]* | "") die "usage: resume <issue>" ;; esac
    issue=$(gh issue view "$1" --json number,url,comments,labels,state) # one read: the labels, the state and the thread
    # on hold (docs/contract.md, reference/decisions.md "Hold"): no stage starts, and an answer is not taken while it holds
    if printf '%s' "$issue" | jq -e --arg l "$WF_STOP_LABEL" 'any(.labels[]?; .name == $l)' >/dev/null; then
      echo "held  #$1: label $WF_STOP_LABEL"
      echo "Remove the label to go on, then run the stage again. Nothing was changed."
      exit 2
    fi
    if [ "$(printf '%s' "$issue" | jq -r '.state // ""')" = CLOSED ]; then # no stage runs on a closed issue: its answer is not taken
      echo "closed  #$1"
      echo "The issue is closed, so no answer is taken. Nothing was changed."
      exit 2
    fi
    all=$(scan_one "$1" "$issue")
    open=$(printf '%s\n' "$all" | awk -F'\037' '$3 == "request" && $7 == ""')
    if [ -n "$open" ]; then # a waiting request keeps the issue parked: resolving another one would drop its label
      while IFS=$'\x1f' read -r n url kind id q secs _ans _prev _choices; do
        echo "waiting  #$n $id ($(age "$secs")): $q"; link=$url # the read that ends the loop empties its variables
      done <<<"$open"
      echo "Answer on the issue (${link:-#$1}), then run the stage again. Nothing was changed."
      exit 2
    fi
    done_rows=$(printf '%s\n' "$all" | awk -F'\037' '$3 == "answered" || ($3 == "request" && $7 != "")')
    f="$(log_dir)/$1.md"; had_log=0; [ ! -f "$f" ] || had_log=1
    log_tail() {
      [ -f "$f" ] || { echo "log: $f (no log on this machine)"; return 0; }
      if [ "$had_log" = 1 ]; then echo "log: $f"
      else echo "log: $f (no log on this machine before this run: it holds only this run's entries)"; fi # `resolve` has just created it
      grep '^- ' "$f" | tail -n 20 || true
    }
    if [ -z "$done_rows" ]; then
      echo "none"
      # an answer was taken and nothing was logged since (the run that took it ended there): show it, so it is not lost
      if [ -f "$f" ] && grep '^- ' "$f" | tail -n 1 | grep -q '^- [^ ]* resumed D'; then log_tail; fi
      exit 0
    fi
    while IFS=$'\x1f' read -r n _url _kind id _q _secs ans _prev _choices; do
      "$0" resolve "$n" "$ans" "$id" </dev/null || exit $? # held or unreadable between the two reads: nothing was taken
    done <<<"$done_rows"
    log_tail
    ;;
  note)
    [ $# -eq 2 ] || die "usage: note <issue> <text | file>"
    tmp=$(mktemp)
    if [ -f "$2" ]; then # a file path: its content, with the marker unless the file starts with one
      { head -1 "$2" | grep -q '^<!-- decision-' || echo '<!-- decision-note -->'; cat "$2"; } >"$tmp"
    else printf '<!-- decision-note -->\n%s\n' "$2" >"$tmp"; fi
    post "$1" "$tmp"; rm -f "$tmp"
    ;;
  log)
    case "${1:-}" in
      --path) [ $# -eq 2 ] || die "usage: log --path <issue>"; echo "$(log_dir)/$2.md" ;;
      --rm) [ $# -eq 2 ] || die "usage: log --rm <issue>"; rm -f "$(log_dir)/$2.md" ;;
      --prune)
        d=$(log_dir); [ -d "$d" ] || exit 0
        for f in "$d"/*.md; do
          [ -e "$f" ] || continue; n=$(basename "$f" .md)
          [ "$(gh issue view "$n" --json state --jq .state 2>/dev/null)" = CLOSED ] && rm -f "$f" && echo "pruned #$n"
        done; true ;;
      *)
        [ $# -eq 2 ] || die "usage: log <issue> <text>"
        d=$(log_dir); mkdir -p "$d"; f="$d/$1.md"
        [ -s "$f" ] || printf '# Coordination log #%s (%s)\n\n' "$1" "$REPO" >"$f"
        printf -- '- %s %s\n' "$(date -u +%Y-%m-%dT%H:%MZ)" "$(printf '%s' "$2" | tr '\n' ' ')" >>"$f" ;;
    esac
    ;;
  check)
    [ $# -eq 1 ] && [ -f "$1" ] || die "usage: check <file>"
    check "$1"
    ;;
  followup)
    [ $# -eq 2 ] || [ $# -eq 3 ] || die "usage: followup <issue> <new issue> [D<k>]"
    id=$(decision_id "$1" "${3:-}"); tmp=$(mktemp)
    printf '<!-- decision-followup D%s -->\nChange request moved to #%s.\n' "$id" "$2" >"$tmp"
    post "$1" "$tmp"; rm -f "$tmp"
    ;;
  status)
    holds=$(held_list)
    pending | while IFS=$'\x1f' read -r n url kind id q secs ans _prev choices; do
      if printf '%s\n' "$holds" | grep -qx "$n"; then
        echo "held     #$n $id: label $WF_STOP_LABEL (an answer is not taken while it holds)"
      elif [ "$kind" = answered ] || { [ "$kind" = request ] && [ -n "$ans" ]; }; then
        echo "answered #$n $id: $ans"
        [ -z "$choices" ] || { spelled=$(reads_as "$choices" "$ans"); [ -z "$spelled" ] || echo "  reads as: $spelled"; }
      elif [ "$kind" = request ]; then
        echo "waiting  #$n $id ($(age "$secs")): $q"
      fi
    done
    waiting=$(pending | awk -F'\037' '$3 == "request" && $7 == "" {print $1}')
    scan agent-decided open | while IFS=$'\x1f' read -r n url kind id q secs ans _prev _choices; do
      if { [ "$kind" = record ] || [ "$kind" = followup ]; } && [ -n "$ans" ]; then
        hint=""; printf '%s\n' "$waiting" | grep -qx "$n" && hint=" (a request on #$n is still waiting: this may be its answer under the wrong D<k>)"
        echo "change   #$n $id: $ans$hint"
      fi
    done
    ;;
  digest)
    due=""; idle=0; cap=$(wf_seconds "$WF_DIGEST_CAP") || cap=7200
    while [ $# -gt 0 ]; do
      case "$1" in
        --due) due=${2:?}; shift 2 ;;
        --idle) idle=1; shift ;;
        --cap) cap=${2:?}; shift 2 ;;
        *) die "unknown digest flag $1" ;;
      esac
    done
    rows=$(pending | awk -F'\037' '$3 == "request" && $7 == ""' | sort -t$'\037' -k6,6nr)
    [ -n "$rows" ] || { [ -n "$due" ] && exit 1; echo "no open decision requests"; exit 0; }
    if [ -n "$due" ]; then
      touch "$due"
      fire=$idle
      while IFS=$'\x1f' read -r n url kind id q secs ans _prev _choices; do
        grep -qx "#$n $id" "$due" || { [ "$secs" -ge "$cap" ] && fire=1; }
      done <<<"$rows"
      [ "$fire" = 1 ] || exit 1
    fi
    count=$(printf '%s\n' "$rows" | wc -l | tr -d ' ')
    repo=$(gh repo view --json url --jq .url)
    echo "$count decision(s) need you:"
    while IFS=$'\x1f' read -r n url kind id q secs ans prev _choices; do
      echo "- #$n $id ($(age "$secs")): $q  $url"
      [ -n "$prev" ] && echo "  preview: $prev"
      [ -n "$due" ] && { grep -qx "#$n $id" "$due" || echo "#$n $id" >>"$due"; }
    done <<<"$rows"
    reviews=$(gh issue list --label agent-decided --state all --limit 100 --json number --jq length)
    echo "Answer on the issue or here (\"385: ok\" takes the recommendations, \"385: 1B 2A\" picks). All: $repo/issues?q=is:open+label:needs-decision"
    echo "FYI $reviews issue(s) with agent decisions to review: $repo/issues?q=label:agent-decided"
    ;;
  *) sed -n '2,53p' "$0" | sed 's/^# \{0,1\}//'; [ -z "$cmd" ] || exit 64 ;;
esac
