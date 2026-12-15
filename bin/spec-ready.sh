#!/usr/bin/env bash
# The `ready` transition of /aw-specify: checks that a spec body records a probe for every behaviour claim, and only
# then sets the issue to `ready`. A spec states how existing code, a tool or the running app behaves; when that is
# wrong, Build or review redesigns. The `## Claims` table makes the evidence visible: ID | Claim | Probe | Observed.
#
#   spec-ready.sh check <body-file>   check only (offline). Prints `ok: <k> claims, <u> unverified` (or `ok: no
#                                     claims (<reason>)`), or one `refused: …` line per problem on stderr.
#   spec-ready.sh <n> <body-file>     the same check, then `gh issue edit <n> --body-file <body-file> --remove-label
#                                     needs-spec --add-label ready`. A refused body makes no gh call. Repeating it is
#                                     the same edit. `WF_REPO` names the repo, else the checkout's.
#
# The body passes when it has a `## Claims` section with either one line `none: <reason, 10+ characters>` (the spec
# states no behaviour of existing code) or table rows `| C<n> | claim | probe | observed |` where
#   - the ID is unique and no cell is blank, a bare placeholder (`<…>`) or TBD/TODO (a pipe inside a cell is `\|`);
#   - an observed cell may be `unverified: <reason>` (counted, never silent); `unverified` alone is refused;
#   - every tag `[C<n>]` elsewhere in the body (outside `## Original notes` and fenced code) has a row.
# It cannot tell whether a sentence IS a behaviour claim: the tag is the author's contract (skills/aw-specify 6.2).
# Exit: 0 passed (and edited), 1 refused or gh failed, 2 usage or unreadable body. Bash 3.2.
set -uo pipefail
usage() { sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }

check() { # check <file>: summary on stdout, refusals on stderr; 0 passed, 1 refused, 2 unreadable
  local f=$1 out rc
  [ -f "$f" ] && [ -r "$f" ] && [ -s "$f" ] || { echo "spec-ready.sh: body file missing, unreadable or empty: $f" >&2; return 2; }
  out=$(awk '
    function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t\r]+$/, "", s); return s }
    function bad(s,  t) { t = tolower(trim(s)); return t == "" || t ~ /^<[^<>"'"'"'=]*>$/ || t == "tbd" || t == "todo" } # a bare <token> is a template placeholder; <a href="x"> is output
    function ref(msg) { print "refused: " msg; nref++ }
    BEGIN { sec = ""; fence = 0 }
    /^[ \t]*(```|~~~)/ { fence = !fence; next }
    fence { next }
    /^## / {
      h = trim(substr($0, 4)); sec = (h == "Claims") ? "claims" : (h == "Original notes") ? "notes" : "other"
      if (sec == "claims") have = 1
      next
    }
    sec == "claims" {
      line = trim($0)
      if (line == "") next
      if (line ~ /^[Nn]one:/) { none = 1; reason = trim(substr(line, 6)); next }
      if (line !~ /^\|/) next
      gsub(/\\\|/, "\001", line)
      sub(/^\|/, "", line); sub(/\|[ \t]*$/, "", line)
      nc = split(line, c, "|")
      for (i = 1; i <= nc; i++) { gsub(/\001/, "|", c[i]); c[i] = trim(c[i]) }
      if (tolower(c[1]) == "id") next
      sep = 1; for (i = 1; i <= nc; i++) if (c[i] !~ /^:?-+:?$/) sep = 0
      if (sep) next
      if (nc != 4) { ref("table row with " nc " cells, want 4 (ID | Claim | Probe | Observed; write a pipe in a cell as \\|): " substr(line, 1, 60)); next }
      id = c[1]
      if (id !~ /^C[0-9]+$/) { ref("row ID \"" id "\" is not C<n>"); next }
      if (id in seen) { ref("duplicate row ID " id); next }
      seen[id] = 1; rows++
      if (bad(c[2])) ref(id ": claim cell is blank or a placeholder")
      if (bad(c[3])) ref(id ": probe cell is blank or a placeholder (name the command, or what would settle it when unverified)")
      if (bad(c[4])) ref(id ": observed cell is blank or a placeholder (the real output, or unverified: <reason>)")
      else if (tolower(c[4]) ~ /^unverified/) {
        r = c[4]; sub(/^[Uu][Nn][Vv][Ee][Rr][Ii][Ff][Ii][Ee][Dd]:?/, "", r)
        if (c[4] !~ /^[Uu][Nn][Vv][Ee][Rr][Ii][Ff][Ii][Ee][Dd]:/ || bad(r)) ref(id ": unverified needs a reason (unverified: <why it cannot be probed>)")
        else unv++
      }
      next
    }
    sec != "notes" {
      s = $0
      while (match(s, /\[C[0-9]+\]/)) { t = substr(s, RSTART + 1, RLENGTH - 2); tag[t] = 1; s = substr(s, RSTART + RLENGTH) }
    }
    END {
      if (!have) ref("no ## Claims section (a table ID | Claim | Probe | Observed, or one line none: <reason>)")
      else if (none && rows) ref("## Claims has both a none: line and rows")
      else if (none && (length(reason) < 10 || bad(reason))) ref("none: needs a real reason of 10+ characters (not a placeholder)")
      else if (!none && !rows && !nref) ref("## Claims is empty")
      for (t in tag) if (!(t in seen)) ref("tag [" t "] has no row in ## Claims")
      if (!nref) print none ? "ok: no claims (" reason ")" : "ok: " rows " claims, " unv + 0 " unverified"
      exit nref ? 1 : 0
    }' "$f"); rc=$?
  if [ "$rc" = 0 ]; then echo "$out"; else echo "$out" >&2; fi
  return "$rc"
}

[ $# -ge 1 ] || usage
case "$1" in
  check) [ $# = 2 ] || usage; check "$2"; exit $? ;;
  *[!0-9]* | '') usage ;;
  *) [ $# = 2 ] || usage
     check "$2" || exit $?
     [ -z "${WF_REPO:-}" ] || export GH_REPO=$WF_REPO
     gh issue edit "$1" --body-file "$2" --remove-label needs-spec --add-label ready >/dev/null || exit 1
     echo "#$1 ready" ;;
esac
