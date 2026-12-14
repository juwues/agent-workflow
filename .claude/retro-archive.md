# Retro archive

Grep only, never read whole. Rows moved out of retro-log.md by a deep retro.

| id | root cause | kind | target | seen | last | status |
|---|---|---|---|---|---|---|
| W1 | no project config: merge-pr after left the live skills stale (main checkout 9 commits behind), prep ran no verify; 3 min | missing-instruction | .claude/issue-workflow.sh | 1 | run_c2462e5895bd | fixed 2026-11-06 .claude/issue-workflow.sh (#30): confirmed at PR #35, prep ran wf_verify and `after` left main at origin/main |
