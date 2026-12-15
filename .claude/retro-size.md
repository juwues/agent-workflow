# Retro context size log

Never loaded into a session. Moved here from retro-log.md (2026-12-14 deep retro); rows up to 2026-12-10 count words, later rows count bytes.

## Context size (words, until 2026-12-10)
| date | run | global/CLAUDE.md | issue-workflow.md | skills/*/SKILL.md | total | note |
|---|---|---|---|---|---|---|
| 2026-11-06 | run_869230114ca7 | 524 / 29 | 424 | 7629 | 8577 | baseline, profile added in #30 |
| 2026-11-06 | run_869230114ca7 (retro) | 524 / 29 | 434 | 7647 | 8605 | no context file changed after #32's merge; +28 is a measuring difference (baseline taken before the PR's last edits), no convergence pass |
| 2026-11-06 | run_2f339c0163f0 | 524 / 29 | 434 | 8026 | 8984 | +379 in SKILL.md: ~330 from 73acf37 (Issue standard, user commit), ~50 from #41/#33-34; no convergence pass on a fresh user change, next retro decides |
| 2026-11-28 | run_895c8ded04d4 | 876 / 5299 | 559 | 11553 | 12988 | +4004 vs 2026-11-06 (7 PRs incl. #39 subagent mode, #64, #40 statuses); no convergence pass, CLAUDE.md far under budget; start-context not measured |
| 2026-11-28 | run_29b9827d36fa | 876 / 5299 | 573 | 11570 | 13019 | wave 1, 8 PRs; +15 words from this retro; no convergence pass; start 53490 (tools 74.7k chars, skill listing 30k chars, instruction files 5.7k chars; no growth cause found) |
| 2026-11-28 | run_b989e24a7d39 | 876 / 5288 | 584 | 13064 | 14524 | wave 2, 5 PRs; +1494 words in SKILL.md from the wave-2 merges (#85 #87 #82), this retro adds ~14; no convergence pass; start-context not measured |
| 2026-11-28 | run_1aa10a63811a | 876 / 5288 | 584 | 13145 | 14605 | wave 3, 7 PRs; +81 words from this retro (3 sentences); no convergence pass; start-context not measured |
| 2026-11-28 | run_c948533a6e8a | 876 / 5288 | 584 | 13089 | 14549 | final wave-run retro; no context file changed besides a 3-line ledger.sh edit; start 54521 (median, tools 74.7k chars, skill listing 30k, instruction files 5.7k; +1031 vs 53490, no growth cause in listed parts); no convergence pass |
| 2026-11-29 | run_8f2390ce41a4 | 876 / 5288 | 584 | 13170 | 14630 | 3 PRs (#102 #104 #105); +25 words from this retro, +~45 from the filing rule added in review; start 53301 (median, -1220 vs 54521); no convergence pass |
| 2026-11-29 | run_5681f7f41713 | 876 / 5288 | 599 | 13250 | 14760 | 4 PRs merged, #111 parked; +15 words profile, +22 aw-coordinate; start 49257 (latest session, below 53301); no convergence pass |
| 2026-12-04 | run_e0077f5c63ab | 876 / 5288 | 669 | 14103 | 15648 | 5 PRs merged; +40 words from this retro (lead acceptance line); start tokens not measured (no interactive start sessions) |
| 2026-12-04 | run_18a8120f6187 | 876 / 5288 | 669 | 14103 | 15648 | 2 PRs merged (161, 163); no prose change (lint in bin/test-guard.sh only); start tokens not measured |
| 2026-12-04 | run_1f2ebd18f20f | 876 / 5288 | 669 | 14103 | 15648 | 2 PRs merged (165, 167); no prose change, W18 moved to inbox #168; start 50501 (unchanged) |
| 2026-12-04 | run_19f748c671af | 876 / 5288 | 669 | 14103 | 15648 | 1 batch (PR 170 parked); +3 words from this retro (task-template clause); start-context not measured; no convergence pass |
| 2026-12-04 | run_06efcd7b96a3 | 876 / 5288 | 669 | 14122 | 15667 | wave 10, 1 PR (#176); +~45 words from this retro (one sentence in task-template.md); start 50150 (median, below 53301); no convergence pass |
| 2026-12-04 | run_b10a4273775b | 876 / 5288 | 669 | 14177 | 15722 | wave 12, 1 PR (#180); +~40 words from this retro (one clause in reference/coordination.md); start 50191 (median, unchanged); no convergence pass |
| 2026-12-04 | run_797d56c12dc9 | 876 / 5288 | 669 | 14273 | 15818 | wave 16, 1 PR (#186); +~96 words from this retro (one clause in aw-specify, one in task-template.md); start 48859 (median, no growth); no convergence pass |
| 2026-12-04 | run_797d56c12dc9 (follow-up) | 876 / 5288 | 669 | 14308 | 15853 | wave 16 follow-up, PR 187 merged; +35 words (aw-retro step 5 clause, aw-coordinate --commit clause); start not re-measured; no convergence pass |
| 2026-12-09 | main-d959e2b6 (orca-review 1.4.301) | 905 / 5444 | 669 | 14580 | 16154 | global/CLAUDE.md +29 words since last row (user edit, 5.4 KB, far under budget); +~25 words in skills/aw-orca-review from this retro (replaced a clause); start 48859 (median, latest sessions are 12-04, no growth); no convergence pass |
| 2026-12-09 | run_485baf1069cf | 905 / 5444 | 669 | 14593 | 16167 | 4 PRs (#195-#198); +13 words in skills/*/SKILL.md vs the last row (the run's PRs net -22, this retro +35 in aw-build); start 53048 (median, +4189 vs 48859: workers' sessions, tools 74.6k chars, skill listing 30.0k, instruction files 5.9k chars, all within +0.2k chars of earlier rows, so no growth cause; the sessions started before #193 merged, expect the skill listing to drop next retro); no convergence pass |
| 2026-12-09 | run_8c1feccc0beb | 905 / 5444 | 669 | 14593 | 16167 | issues 199-201 (PRs 203, 204 and the one for 200; macOS queue-cancels cost 45+ min); +~70 words in reference/coordination.md (not a counted file); start 50697 (median, -2351 vs 53048); no convergence pass |
| 2026-12-09 | run_8c1feccc0beb (coordinator ledger) | 905 / 5444 | 669 | 14593 | 16167 | no context file changed (coordinator ledger only: PR 206 already handled the leads' ledgers); start 50697 (median, unchanged); no convergence pass |
| 2026-12-09 | run_854dad5e3d2a | 922 / 5541 | 669 | 14593 | 16184 | 1 PR (#209); no context file changed by this retro (watch list rows only); global/CLAUDE.md +17 words since the last row (user edit, 5.5 KB, far under budget); start 50965 (median of 5 worker sessions, +2106 vs 48859 of 12-04: tools 74.6k, skill listing 30.0k and instruction files 5.9k-6.0k chars are unchanged, so the delta is the workers' task prompt (13 KB lead spec), not a growth in always-loaded parts); no convergence pass |
| 2026-12-10 | run_829b1890cdbf | 922 / 5541 | 669 | 14834 | 16425 | 1 PR (#214) + Orca 1.4.304 review + release v2.8.0; skills/*/SKILL.md +241 words since the last row (the run's own PRs and the Orca review, +~35 from this retro in aw-specify); start 51391 (median of 5 worker sessions, +2426 vs 48859: tools 75.2k, skill listing 29.9k, instruction files 6.0k chars unchanged, so the delta is task prompts); no convergence pass |

## Context size (bytes)
| date | run | global/CLAUDE.md | issue-workflow.md | skills/*/SKILL.md | total | note |
|---|---|---|---|---|---|---|
| 2026-12-14 | deep retro | 5535 | 4888 | 109237 | 119660 | first byte row; skills over the 12288 cap: aw-coordinate 20187, aw-ui-design 20281, aw-build 13018; start 53238 (median of the latest 5 sessions, +1847 vs 51391 of 12-10: tools 74.9k, skill listing 30.1k, instruction files 5.9k-6.0k chars unchanged, no growth cause); no skill file changed by this retro |
| 2026-12-15 | deep retro (main-72eed850) | 5535 | 4888 | 80836 | 91259 | convergence pass: aw-coordinate 20162 -> 12266, aw-ui-design 20281 -> 10703, aw-build 13018 -> 12177, no SKILL.md over its cap; moved to on-demand files: aw-coordinate waves.md, events.md, aw-ui-design first-round.md, handover.md, batch.md (net -2204 bytes over all changed .md); skills/*/SKILL.md on main before this retro 99151 (the 12-14 row's 109237 is not comparable); start 53238 (median of the latest 5 sessions, unchanged; tools 56-75k chars, skill listing 30.1k, instruction files 5.9-6.0k) |
