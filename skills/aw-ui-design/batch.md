# Several issues on one surface

Read by `/aw-ui-design` for a design batch (the task names several issues, or the user asks for it). Everything in `SKILL.md` runs once for all of them, on one branch `proto/<lowest n>-<slug>` and in one prototype, so the user reviews the surface as a whole:

- guard, phase label and brief per issue (the Resume step for every issue of the batch before acting on any answer: each has its own request; while one still waits, say which and stop, the answers already taken stay in the log); current-state review, screenshots and tech check once for the shared surface
- variants per issue's question. Questions that do not interact are separate numbered questions (section 7), each with its own switcher key, and the user combines them freely; questions that interact are one question whose options are the combinations
- each issue gets its own round comment and its own decision request (its questions), all with the same `Preview:` and all posted in one go, so the digest shows them together and the user answers in bulk
- at the handover each issue gets its own `## UX decision` linking the shared prototype, and its labels move with the others
- more open questions than one round can show clearly: finish the first issues' round, then the next on the same branch, and say so in the report; the PR still converges unless the coordinator or the user keeps an issue apart
