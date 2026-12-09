# compat

`renames`: the old and new skill names, one `<old> <new>` pair per line, from the v1.0.0 rename on (a skill may have
several old names). `install.sh` reads it: it prints the map when it drops a link under an old name, finds the retired
Orca update check hook by its old path, and notes a copy the user kept by hand under an old name without touching it.

The old script paths that lived here for one release (`orchestrate-gh-issues/`, `aw-orchestrate/`,
`workflow-retro/ledger.sh`) were removed after v1.0.0 (juwues/agent-workflow#41): the shared scripts live in
[`bin/`](../bin) (`~/.claude/agent-workflow/bin/`), the coordinator's own in `skills/aw-coordinate/`, the ledger in
`skills/aw-retro/`. A rerun of `install.sh` drops their leftover links in `~/.claude/skills/`.

`bin/test-compat.sh` checks the map and that no old skill name is left anywhere outside this folder.
