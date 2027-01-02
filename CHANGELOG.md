# Changelog

What changed for someone who uses the skills, release by release. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), versions follow [Semantic Versioning](https://semver.org)
as [docs/releasing.md](docs/releasing.md) applies it to this repo. A change that needs an action from the user goes
under **Breaking**, first in its release: `install.sh --update` prints those entries after an update.

## [Unreleased]

### Added

- `git config agent-workflow.ledgerDir <absolute path>` makes `ledger.sh` keep the friction ledgers and the retro history in that directory, so several clones of a repo (cloud sessions) share one store. Unset, nothing changes.

### Changed

- `/aw-ui-design` asks the user only what is theirs: a new look or animation, a new or changed flow, an automatic change, a changed meaning or scope, a close call. A question with one clear winner that is cheap to change later is decided by the agent (`agent-decided`), and a round with no question left goes straight to the handover.
- `/aw-ui-design` walks 3-5 scenarios from the product docs' journeys in the brief, and the review pass runs on the rendered options before the user sees them instead of on the chosen one afterwards.
- `/aw-build` posts the Look comment as soon as the change renders, before the checks and the PR, and does not wait for an answer. A correction on the issue joins the same build; a second Look comes only when a later fix visibly changed the result.

### Fixed

- `merge-pr.sh section` refuses a body with two `## <heading>` lines instead of replacing only the first, and `merge-pr.sh review-check` (so `prep`) names a second `## Review` heading: a stale placeholder above the real section no longer hides it.
- `next.sh start --wait` says on stderr when it does not poll because a worker of the Run is running (that worker's report wakes the coordinator), so no coordinator writes its own retry loop.
- `/aw-orca-review` no longer stops with "Orca not ready?" on Orca versions whose `--help` is long. It also stops cleanly where Orca is not installed (a cloud session), updates the checkouts it scans first, and keeps the paths that run without Orca.
- The message templates for workers and the coordinator single-quote `--subject` and `--body`, so the shell no longer runs backticks inside a report.
- `next.sh` says "do not rerun blindly" only when a failed worker start names a `failedStage`; otherwise (Orca is restarting) it says to follow the CLI's next step.

## [2.13.0] - 2026-12-17

### Added

- `merge-pr.sh section <pr> <heading> <file>` writes one `## <heading>` block of a PR body (replace, or insert before `## Review` / the attribution line) and nothing else. It reads the body fresh, refuses when the body changed before the write and reads it back, so the review, delta-review and device-check helpers no longer overwrite each other's section when they run in parallel. Their task-template stages call it instead of describing a whole-body edit.

### Changed

- `decide.sh note <n>` takes a file path as well as text (the marker is added unless the file starts with one); a path used to be posted as literal text.

## [2.12.0] - 2026-12-16

### Added

- `next.sh` holds worker starts by a machine budget, so several `/aw-coordinate` sessions on one machine no longer pile up their workers and gates. A queued task starts only while the dispatched workers of every Orca Run on the machine are below `WF_MACHINE_MAX_WORKERS` (default `6`; a lead's helpers take no slot) and the 5-minute load average is not above `WF_LOAD_MAX` (default `auto`, 1.5 × CPUs; `0` turns either check off). A held task stays queued and `next.sh` prints `held: <reason>`; with no worker of the Run running, its end line names `next.sh start --wait <secs>` (run in the background) to wait for the budget; `--ignore-budget` skips it for one call. An unreadable worker list or load reading never holds a start (#228).
- Heavy non-worker jobs take machine-budget slots. A project (or the global settings file, for every repo on the machine) may define `wf_heavy_jobs`, which prints one line per heavy job running now (a native build, a booted simulator, a build daemon); each line counts as one slot of `WF_MACHINE_MAX_WORKERS` beside the workers, and the `held:` line names the jobs. A failing hook, or one running over 10 s, warns and counts nothing. `next.sh budget` shows what a start would see now (workers, heavy jobs, cap, load, verdict) without starting anything (#230).
- A device-check helper for PRs that touch device code. A project lists its device paths in `WF_DEVICE_GLOBS`, names its device skill in `WF_DEVICE_SKILL` and its device matrix and limits in the profile's new optional "Devices" section. A lead whose PR touches those paths (`bin/device-check.sh due <pr>`) starts the helper beside the reviewer (`spec.sh device-check --helper`, the default model, a port of its own); it takes the machine-wide device lock (`device-check.sh lock`/`unlock`/`status`: one device check per machine, a lock older than `WF_DEVICE_LOCK_TTL`, default 2h, is taken over), runs the skill and writes one table into the PR body's `## Device check`. It takes no worker slot; a failing row the lead cannot fix becomes an `-> open` line in `## Review`, which holds the merge (#231).

### Changed

- `ORCA_MIN` raised: update Orca to it (`install.sh --check` and the `/aw-coordinate` preflight warn below it). Before `/aw-coordinate` relays an interactive issue's worker question to you, it now sends that worker an `Asking the user` mail threaded to the question. That mail keeps the question open, so the worker no longer decides on its own while you are being asked. Orca versions older than `ORCA_MIN` lack this hold.

### Fixed

- The merge gate also holds when the merging session runs outside the PR's repo (a bot coordinator in its own home folder, a cross-repo `-R` merge). Claude Code loads a project's hooks only in a session started inside it, so the repo's pre-merge hook never fired there. The new `merge-pr.sh gate <pr> -R <owner/repo> [-C <checkout>]` runs that repo's own PreToolUse hooks for Bash on the merge call and records the gated head; `guard.sh` refuses a `gh pr merge` from such a session unless it carries `--match-head-commit <sha>` of a passed gate. Sessions inside the repo merge as before (#233).
- The merge gate's follow-ups. `merge-pr.sh prep`'s `ready:` line names `merge-pr.sh gate` before the merge when the session runs outside the PR's repo, so following it no longer hits guard.sh's block (inside the repo it is the plain merge, as before). A gate that is stopped or killed ends its running hook (an E2E tier) instead of leaving it behind. `guard.sh` reads PR URLs on a GitHub Enterprise host like github.com ones, so a gated URL merge passes and an ungated one is checked. A failed head read after the hooks reports the `gh` failure, not a moved head (#236).

## [2.11.0] - 2026-12-15

### Changed

- `/aw-coordinate`, `/aw-ui-design` and `/aw-build` are shorter, each under the 12 KB skill cap. Parts only some sessions need moved to files read on demand: `/aw-coordinate` waves (`waves.md`) and rare events (`events.md`: chat errors, usage limits, failed workers, permission prompts, Tandem pushes, a lost session); `/aw-ui-design` the first round's brief, variants, tech check and medium (`first-round.md`), the handover (`handover.md`) and design batches (`batch.md`). The round comment's shape now lives only in `docs/decision-format.md`, which `decide.sh check` enforces. The `gh … is older than …` note names the fallback without `--attach` itself.

## [2.10.0] - 2026-12-15

### Added

- `/aw-specify` records a probe for every behaviour claim before an issue becomes `ready`. The spec template has a `## Claims` table (ID, claim, probe command, observed output); a statement about how existing code, a tool or the running app behaves is tagged `[C<n>]` and needs its row, a claim that cannot be probed says `unverified: <reason>`, and a spec that states none says `none: <reason>`. The new `bin/spec-ready.sh` checks the body and only then runs the `ready` label edit (`spec-ready.sh check <file>` checks alone); it refuses a tag without a row, a blank or placeholder cell, a duplicate ID and a bare `unverified` (#222).

### Changed

- `/aw-retro` judges the whole instruction set, not the single fix. A session retro no longer writes a prose rule for a cause seen once (it corrects wrong instructions and adds mechanisms, and watches the rest). A new *deep retro* runs every 7 days or 10 retros on the strong model tier (`WF_MODEL_STRONG`): `ledger.sh due` prints `deep retro due` next to its usual line (`ledger.sh close` records each retro, `deep-start` claims a deep retro for 24 hours so parallel sessions do not start a second one, `deep-done` restarts the cadence). It reads the whole watch list, decides every cause family seen 5+ times (a mechanism, an `inbox` issue, or `accepted`), deletes old single-sighting rules nobody hit, runs the convergence pass over on-demand files too, and prunes the log into `retro-archive.md`.
- New `skills/aw-retro/retro-check.sh`: `delta <base-ref>` reports the net bytes a retro adds to the instruction files against the merge base (renames followed, `docs/` and READMEs skipped) and fails when a file over its cap grows (CLAUDE.md and the profile 20 KB, SKILL.md 12 KB, other files 8 KB); `caps` lists the files over cap; `residue` flags incident history left in rules ("25 min lost", "(8 min, #469)", run ids).
- The running log holds the watch list only; context-size rows go to `retro-size.md` beside it, measured in bytes.
- `/aw-coordinate` takes each worker's model and effort for the final report from `orca orchestration worker-show` (the configured model and the effort the provider admitted), one line per Dispatch; `next.sh` no longer copies the start reply to `<n>-<stage>.receipt.json`. `ORCA_MIN` rises to the version that added these fields.

### Fixed

- A coordinator that lost its session looks at a Run with `run-show`, not `run-use`: Orca's help now says `run-use` it unbinds the chat from every other Run it coordinates.
- Orca 1.4.305+ tells every worker to send `worker_done` at once when its work waits on CI or a review: the lead and wave-coordinator briefs now say that a helper or worker they started is not such a wait, so a lead no longer reports `READY` before its reviewer helper has reported. `/aw-orca-review`'s cleanup note no longer claims Orca never deletes Claude transcripts (its transcript toggle and, since 1.4.307, the low-disk cleanup dialog can). `ORCA_TESTED` moves to the reviewed version.

## [2.9.0] - 2026-12-11

### Changed

- `/aw-setup` drafts `WF_PROTO_CMD` (how a prototype preview starts) instead of leaving the default `npm run dev` to the first preview: `detect.sh` prints the raw dev script as `dev_script`, and the skill leaves the line unset when it fits (one server reading `PORT`) and drafts a `{port}` command, marked `(guess)`, when the server takes its port as a flag, starts several servers, hard-codes its port, lives in a sub-folder or needs an env var for demo data. `/aw-setup update` proposes the line for an existing config that lacks it (#215).

### Fixed

- `bin/test-proto-serve.sh` no longer fails now and then on `port: another issue gets the next one` (`want '54333' got '54334'`): the `port` tests took `X`, `X+1`, `X+2` from one kernel-assigned port, so a listener of a parallel suite on `X+1` made `proto-serve.sh port` skip it, as designed. They now take a block of three free ports below the ephemeral range (#219).

## [2.8.0] - 2026-12-10

### Fixed

- `sweep.sh` names the reason when Orca keeps a worktree it was asked to remove (Orca 1.4.302+ exits 1 and prints the reason on stdout, which the sweep did not capture): the "kept" line now ends with Orca's last output line instead of an empty `orca worktree rm failed: `.
- A killed coordinator's registration in `${WF_RUNS_DIR:-~/.claude/aw-runs}` is cleaned up: every `register.sh write` (each Run start or resume in an Orca chat) removes the registrations whose chat Orca no longer knows at all (not in `orca agent list`, and `orca agent show` answers `agent_unknown`) and that are older than 7 days, asking this machine's Orca (`--environment local`); `register.sh prune` does the same by hand. Orca keeps the record of a closed chat, and a chat asleep mid-turn looks like a closed one, so those files mostly stay until Orca forgets the chat (#216). Nothing is removed when Orca's chat list is missing, incomplete or lacks the calling chat, nor a file another chat rewrote meanwhile (#213).

### Changed

- Board client contract v2: a Push from Tandem is now a chat message, `orca agent send <orca_session_id> "tandem push: <owner/repo>#<n> <feedback|start>"`, which reaches and wakes the coordinator; v1's `orchestration send --type status` was refused from the installed Tandem (no terminal) and never woke anyone. A coordinator in an Orca chat registers its chat for its Run in `${WF_RUNS_DIR:-~/.claude/aw-runs}/<run_id>.json` (`skills/aw-coordinate/register.sh write` after `run-create`/`run-use`, `remove` when nothing of the Run waits on the user any more); the golden fixtures gain `registration.json`. A coordinator in a terminal or in subagent mode registers none and gets no Push (#211).

## [2.7.1] - 2026-12-10

### Fixed

- A CI job that GitHub dropped from the queue without ever giving it a runner (a runner-less cancel: cancelled, no runner, no steps, 10+ min queued, in a run that concluded failure, proven from the jobs API) no longer reads as a red gate. `merge-pr.sh prep` and `release.sh` (the wait for the release commit's CI, a resume included) rerun its run once (`gh run rerun <run> --failed`, while the run is on attempt 1) and wait for the rerun's own result. Dropped again, with `WF_NO_WAIT_CI=1` or before a cut, they stop with a distinct message that names the rerun command. A real failure, a timeout, a cancel with steps and a run cancelled by a newer push read as before (#207).

## [2.7.0] - 2026-12-09

### Fixed

- A sprint tracker no longer stays open after its sprint ended: `merge-pr.sh prep` refuses a PR that closes a sprint member without `Closes #<tracker>`, and the sweep closes an open tracker whose non-dropped members are all closed and that no open PR belongs to (`bin/sprint-close.sh`; it keeps a tracker it cannot prove finished and says why). `reference/sprint.md` says to put a chat answer about a member onto the tracker with `decide.sh answer` and `resolve`, and what the tracker's integration-branch line looks like (#201).

### Changed

- `guard.sh` blocks a `pgrep -f` wait loop whose pattern matches the command's own text (it never ends: a forked copy of the shell carries that text), with the fix in the message, and it now checks Monitor commands as well as Bash ones: the workflow skills register it with `matcher: Bash|Monitor` (#200).
- `merge-pr.sh prep` waits for the CI of the head it leaves instead of exiting `WAIT` as soon as CI has not started: it polls the same checks every 30 s for up to 20 min (`MERGE_PR_CI_WAIT`, `MERGE_PR_CI_POLL_SECS`; `0` restores the immediate `WAIT`) and ends `ready`, `NOT READY` at the first failed check, or `WAIT` with the time waited. A PR head that moves during the wait is never read as passed. The coordinator runs prep as an awaited background command, one call per PR, with no manual rerun after each serial merge (#199).
- The shipped heavy model tier (`WF_MODEL_HEAVY`) is `opus` instead of `claude-fable-5-2`: in the built-in defaults, the `balanced` and `quality` presets of `install.sh` and the docs. An existing install keeps the heavy model it recorded; `install.sh --model-heavy opus` changes it (#194).
- `merge-pr.sh sweep` (and the sweep after a merge) also removes the worktree of a numbered branch that never became a PR head (an issue workspace whose PR came from another branch) once its issue is closed and it holds no commit off the default branch, and a lockfile that `npm install` rewrote (`WF_DIRTY_OK_GLOBS`) no longer keeps a finished worktree: it is discarded on removal and named in the output (#191).
- A repeated `tandem push ... start`, or a second coordinator, no longer starts a second lead for an issue another Run of the repo already works: `next.sh`'s duplicate guard sees the Tasks of every Run (a Task whose spec names another repo does not count), and `docs/contract.md` now says Todo means "staged or handed, not started": only a push or a launch hands an issue over (#189).
- `next.sh` keeps the spec and start receipt of every round: a stage that starts again for an issue writes `<n>-<stage>-<k>.spec` and `.receipt.json` instead of overwriting the first start's, so the final report can prove each Task's model (#190).
- A typed `/aw-build` runs on sonnet for that turn (its frontmatter `model:`), not on the session's model; a lead that calls it through the Skill tool keeps its tier, so hard builds on the heavy tier stay there. Its copy-pass and design-gate sub-agents name the default tier (#192).
- The eight `aw-*` skill descriptions are 42% shorter (2,925 to 1,689 characters), so other skills keep their descriptions in Claude Code's skill list; `.claude/test-docs.sh` caps them at 240 characters each and 1,700 together (#193).
- A design round's prototype worktree survives Orca's Workspace Cleanup: since Orca 1.4.297 the "released orchestration workers" rule removes it once its round worker is released (the proto branch is pushed), so the coordinator checks it before each round or local preview link and re-creates it from the kept branch.

## [2.6.0] - 2026-12-04

### Changed

- The coordination rules run `merge-pr.sh prep` of a long-verify repo as a background command that is awaited, never a foreground call that outruns its timeout.
- A design round's local preview stays up between rounds: `decide.sh resolve` no longer stops it (it runs until the issue leaves Design or closes), design rounds run on a worktree the coordinator makes with `orca worktree create`, and a port another program took after it was handed out is never stopped (`spec.sh swap-port` gives the worker a fresh one, `proto-serve.sh port` moves a taken preview port) (#177).
- The lead worker runs `merge-pr.sh review-check` on the pushed PR body before it reports READY, so a missing `## Review` section no longer reaches the coordinator.
- A test run can no longer write the real prototype-server registry (`~/.claude/proto-serve`): `test.sh` gives every suite a temp `WF_PROTO_DIR`, and `proto-serve.sh` refuses the real registry while `WF_TEST_RUN` is set without one (#184).

## [2.5.0] - 2026-12-04

### Added

- `bin/test-guard-differential.sh`: a generated test that checks every option of every wrapper and shell `guard.sh`
  unwraps, in every form and position, against the bare call (#168).

### Fixed

- `guard.sh` now sees a guarded `gh` call behind `nice`, `timeout`, `sudo`, `xargs`, `stdbuf`, `setsid`, `caffeinate`,
  `exec -a`, `command -p` and `time -p` (also behind `busybox` and as `gtimeout` & co), inside `rbash`, `lksh` and
  `pwsh -c`, and inside a `$(…)`, quoted or not (#160); `env -C $(mktemp -d) gh …` no longer splits into two calls.
- `guard.sh` now also sees a guarded `gh` call in a backtick substitution, in a `$(…)` of an unquoted heredoc body or of
  `$((…))`, behind `doas`, `ionice`, `chrt`, `taskset`, `flock`, `unbuffer` and `script`, in `watch`, `flock -c`, `script -c`,
  `fish -C` and `pwsh -EncodedCommand`, and reads a relative body file of `pwsh -WorkingDirectory DIR` in DIR (#166).
  `{ gh pr merge 5; } 2>"$(mktemp)"` is no longer blocked as a chain, and `nice S=/x` or `busybox time cd` no longer
  change the variables or the directory the guard tracks.

## [2.4.0] - 2026-12-04

### Added

- A generic release step for every repo (#120): when the profile's "Orchestration" has a `release:` line,
  `/aw-coordinate` dry-runs `bin/release.sh` after a run's last merge and asks in its final report; `/aw-setup` detects
  a Keep-a-Changelog `CHANGELOG.md` and offers the line. The profile template (now version 2) has the field.
- Profile field "Verification" `fast checks` (#147): checks that run in seconds (a docs lint, a size budget); Build runs
  them early and again before the PR, and Specify names them for docs-touching specs.
- Optional profile section "Evals" (#148): a project with ranking, matching or AI output names its measure command,
  baseline and regression rule; Build measures before and after when a change touches what it measures and puts both
  results in the PR body.

### Fixed

- `merge-pr.sh prep` no longer skips the CI round when the base and the PR both change a `merge=union` path such as
  `CHANGELOG.md` (#157): GitHub merges without the union driver, so such a PR stayed `CONFLICTING` after a `ready`;
  prep now pushes the locally merged head and names the path (`merge=union: GitHub merges without it`).
- Parallel `next.sh settle --port` / `spec.sh release-port` calls no longer leave stale port reservations (#146): reserve and release of `<ledger>/ports` run under one lock; a release of a port that was not reserved, or against a ledger dir that does not exist, now says so instead of reporting `port freed`.
- `wt.sh init` takes a branch over from an earlier stage's worktree even when Claude Code's agent lock is still on it (#142); a lock set by anyone else still stops it (exit 3).
- A PR body line `Fixes other/lib#12` no longer counts as closing this repo's issue #12 (#145): `merge-pr.sh` (prep's
  hold and decision checks, `after`, `defer`, `issues-of`) and `plan.sh` count `owner/repo#<n>` only when it names the
  PR's own repo (any case); the guard still accepts it as the PR's issue link.
- `decide.sh request` writes `Options with screenshots:` only when the request links an overview or a section holds an image, and refuses a look choice (the word "look" in the question or a label) without an image per section, an `Overview:` or a `Preview:` link.
- `decide.sh record` and `request` number a new decision above the issue body's `## Decisions` list, not only above the decision comments.
- The guard hook reads shell options per shell (#116): `zsh -c -O '…'`, `zsh -cO`, `zsh -c -oerrexit`, `zsh -1c`, `<shell> -c +` and `dash -c '…'`
  no longer hide the wrapped `gh` call from the body and merge-chain checks.
- The guard hook scans `ksh -c '…'` and the other shells it has no option model for (mksh, ash, yash, `busybox sh`, csh,
  tcsh, fish; fail closed: every non-option word may be the script), and sees through `env` (its options and assignments,
  `-C` and `-S` included) and `nohup` (#155).

## [2.3.0] - 2026-12-02

### Added

- Sprint mode, opt-in (#122): with `WF_SPRINT=on` (default `off`; a run's "als Sprint" / "ohne Sprint" overrides it)
  `/aw-coordinate` sorts user-testable issues into a sprint, builds them fast into an integration branch, hands you one
  test build per round with a "try this" list, and asks per issue: passt, change or drop. After every issue is passt or
  dropped, one hardening run per sprint verifies the whole sprint and opens one PR into the default branch. The loop:
  `reference/sprint.md`; project facts: the new optional profile section "Sprint" (`/aw-setup` offers it);
  `spec.sh` stages `sprint` and `harden`; `plan.sh` shows an open sprint PR as step `sprint`.
- Sprint, after the pilot (#127, #129): an AC self-check before `READY`, the profile's design-quality gate per sprint
  build, bug fixes in hardening may change visible state when named, a clear bug fix with nothing to taste goes classic,
  and hardening runs the full E2E gate once on its final head.
- One-time worktree setup (#132): a new optional config hook `wf_setup` (dependencies, interpreter or venv,
  per-worktree links; without it `wf_install` serves). `merge-pr.sh prep` runs it once per worktree before the base
  merge and verify, and in subagent mode `wt.sh init` runs it right after the branch switch, so a fresh worktree no
  longer fails its first verify as if the code were wrong.

### Fixed

- `merge-pr.sh prep` records a verify that rebuilds committed output under `WF_REGEN_GLOBS` with the same bytes
  (#133), so reruns say "verified before by prep" again; changed output there is NOT READY with a pointer to `wf_regen`.
- Subagent mode (#134): the sweep keeps Claude Code's locked agent worktrees with an unlock hint instead of failing,
  and `merge-pr.sh after` fast-forwards the main checkout itself when the project has no `wf_after_merge`.
- Preview start command (#138): `WF_PROTO_CMD` in `.claude/issue-workflow.sh` says how `proto-serve.sh start` launches a
  preview (`{port}` is replaced by the port, `PORT` stays exported, default `npm run dev`), so a dev server in a
  subfolder or one that ignores `PORT` gets one preview per issue. A server that comes up on another port than the
  registered one is stopped with an error naming both, instead of a registry line that says `down`.
- Design gate by size (#138): the profile's "Design quality" has an optional `gate (light)` for a state, style or
  content change of an existing component, `gate` stays the full tier for a new or restructured surface. The PR body
  names the tier (`Design gate: <full|light> · <why> · <result>`); the worker brief no longer names a tool, so the
  profile's slot decides.
- The scripts find their siblings when called through the skill link (#131): `plan.sh` said "round state unreadable",
  `spec.sh design` found no preview port and `proto-serve.sh` was not found whenever a `bin/` sat next to the link root
  (`~/.claude/bin`). Every script now resolves its own directory physically.
- Subagent mode (#136): the generated brief tells a Claude Code subagent from the start to run one simple command per
  Bash call (no chains, `cd <path> &&`, heredocs or variables across calls), to write bodies and scripts with the Write
  tool, to keep its scratch files in its own `w<issue>-<stage>/` folder (the scratchpad is shared by every subagent), to
  stop its background jobs and send one final message; the coordinator ignores a repeat of a settled worker. Every brief
  names the missing `workflow` token scope for a `.github/workflows/` push, and says `wf_pr_body_check` applies only
  when the project defines it.
- `Part of #<n>` is accepted by `guard.sh` as it is by `merge-pr.sh prep` (#135): the PR-issue link is one rule in
  `bin/lib.sh` (line-leading `Closes`/`Fixes`/`Resolves`, `No-issue:` or `Part of`) used by the guard, `prep` and
  `plan.sh`. A `Closes #<n>` in the middle of a line no longer passes the guard (it already failed `prep`).

### Changed

- New-repo onboarding fails early instead of stalling (#137): `settings.sh profile` names the UI sections a UI profile
  lacks and warns when `gh` is older than `GH_MIN` (also in the `/aw-coordinate` preflight); the skills name a fallback
  without `gh issue comment --attach`; `install.sh --check` lists the `prototype` skill; `merge-pr.sh prep` refuses a
  space-separated `WF_REQUIRED_CHECKS` (it is comma-separated) instead of waiting; `preflight.sh --repo <owner/name>`
  stops a session in another repo than the input names and subagent mode prints the session repo.

## [2.2.0] - 2026-11-29

### Added

- `bin/release.sh` cuts a release (#119): it proposes the version from `## [Unreleased]`, moves the entries under the
  new version, commits, pushes, waits for CI, tags and creates the GitHub release; `--dry-run` shows the plan first. It
  refuses a dirty tree, another branch, a branch behind `origin`, red CI on HEAD or an empty Unreleased section. A repo
  can add its own check with `wf_release_check` in `.claude/issue-workflow.sh`. Steps: docs/releasing.md.
- `merge-pr.sh defer <pr> <n> <m> D<k> [<text>]` marks a review finding the user deferred (#103): it rewrites the one
  `-> open` line of the PR body's `## Review` to `-> deferred #<n> (user, #<m> D<k>)` after checking that decision D<k>
  on #<m> was answered, and changes nothing else in the body. `review-check` and `prep` accept a deferral only in that
  spelling.

### Fixed

- `merge-pr.sh prep` lets a PR correct a released CHANGELOG entry or the preamble (#100): only a line added alone under
  a released version is refused (the line a base merge moved there), and a deliberate one passes with the PR-body line
  `Changelog: released-edit`.
- `merge-pr.sh -C` and `-R` find the right GitHub repo for more checkouts (#100): SSH host aliases, a fork checkout (its
  `upstream`, or the remote `gh repo set-default` chose, wins over the fork's `origin`), and `gh repo view` when no
  remote names GitHub.

### Removed

- Prototype previews no longer restart at login (#108): `install.sh --proto-agent` (the LaunchAgent on macOS, the
  `systemd --user` unit on Linux), its install prompt, the `WF_INSTALL_PROTO_AGENT` setting and `proto-serve.sh
  ensure` are gone. Nothing to do: the next `install.sh` or `install.sh --update` removes the login job it installed
  (only the one of its own config dir), and the old flags are ignored with a warning. After a reboot,
  `proto-serve.sh list` shows a preview `down` and `proto-serve.sh start <n> <worktree> <port>` brings it back.

## [2.1.0] - 2026-11-29

### Changed

- `merge-pr.sh prep` skips the CI round when the base change touched none of the PR's files (#94): it still merges the
  base and verifies the merged tree locally, then pushes nothing and lets the pushed head's CI decide; it prints the skip
  or the reason there is none. `WF_PREP_SKIP_DISJOINT=0` turns it off.

## [2.0.0] - 2026-11-28

### Breaking

- The old script paths are gone: `~/.claude/skills/orchestrate-gh-issues/<script>`,
  `~/.claude/skills/aw-orchestrate/<script>` and `~/.claude/skills/workflow-retro/ledger.sh` (the `compat/` folders
  that served them for v1.0.0). Use `~/.claude/agent-workflow/bin/<script>` for the shared scripts,
  `~/.claude/skills/aw-coordinate/` for the coordinator's own and `~/.claude/skills/aw-retro/ledger.sh` for the
  ledger. Run `install.sh --update` (it drops the leftover links, never a real folder) and restart open sessions and
  coordinators. The skill rename map stays in [compat/renames](compat/renames).
- `merge-pr.sh prep` refuses a PR worktree with uncommitted changes or untracked, not-ignored files. If your setup
  rewrites a lockfile other than `package-lock.json` (`yarn.lock`, `pnpm-lock.yaml`), add it to `WF_DIRTY_OK_GLOBS` in
  `.claude/issue-workflow.sh`; gitignore verify output that is not ignored yet.

### Added

- `merge-pr.sh prep` can resolve a merge conflict limited to generated files (e.g. visual baseline PNGs): set
  `WF_REGEN_GLOBS` and `wf_regen` in `.claude/issue-workflow.sh` (template: `reference/project-config.sh`) and prep
  takes the base's version, runs `wf_regen` and commits the result instead of stopping for a fix worker. Off by default.
- New skill `/aw-inbox`: triages the open `inbox` issues (screens all first, then routes each into a lane, merges,
  splits or closes it with evidence, or keeps it with a question). It ships here now and replaces a
  `gh-inbox-dispatcher` skill you may have kept by hand: `install.sh` leaves such a copy in `~/.claude/skills/`
  untouched and says it can be removed.
- `issue-status.sh cutover [--apply]` moves the `phase:*` labels of open issues to GitHub issue statuses (dry run by
  default, safe to rerun); `/aw-setup` detects whether a repo has issue statuses and recommends `WF_PHASE_LABELS=off`
  only then. This repo runs with the switch off. Steps: docs/phase-label-cutover.md.
- `settings.sh profile` reports a `Full text:` pointer whose partial is missing and a partial no pointer names.
- `merge-pr.sh prep` and `after` take `-R <owner/repo>` (or `-C <checkout>`) for a pull request of another repo: they
  run with that repo's config, worktrees, main checkout and coordination logs, so a two-repo change no longer needs a
  plain `gh pr merge -R` without its own gate.
- `merge-pr.sh prep` refuses a pull request whose `CHANGELOG.md` line sits under a released version after it merged
  the base (a branch from before the release): move the line under `## [Unreleased]`, commit, rerun prep.

### Changed

- `/aw-coordinate`: on the `reviewer` route the lead now starts its own independent reviewer (an Orca helper worker,
  or a subagent in subagent mode), fixes the findings itself and has each fix round delta-reviewed, so the PR reaches
  the merge queue without the coordinator starting reviewer, fix or delta-review workers. Helpers take no worker slot.

### Fixed

- `merge-pr.sh prep` waits for the pushed head's CI by GitHub's workflow runs instead of reading check names from the
  workflow YAML: a renamed job, a matrix leg or a `needs` job is waited for until its run completes, never dropped by
  name. Files an earlier prep verify left count as its own only while their content is unchanged (also non-ASCII
  names), and a failed `wf_regen` after a dependency install leaves the tree exactly as before the merge.
- `merge-pr.sh prep` installs the dependencies after a large base merge that changes `package.json`; it skipped the
  install when the list of merged files was longer than a pipe buffer.
- `install.sh` no longer touches a login agent of another config dir: a run with a scratch `CLAUDE_CONFIG_DIR` or
  `HOME` leaves the real proto-serve LaunchAgent or systemd user unit alone (it warns when `--proto-agent` asks).
- `install.sh --no-global-rules` and `--uninstall` keep a link of your own that only ends in the checkout
  (`~/.claude/CLAUDE.md -> ~/dotfiles/CLAUDE.md -> <checkout>/global/CLAUDE.md`), as before v1.0.0.
- `install.sh --update` no longer reprints a Breaking entry that was only reworded.
- `install.sh --check` names the Linux install of `gh`, `jq` and `python3`, not only Homebrew.
- The task template lists the ledger kinds (a test keeps it in sync with `ledger.sh kinds`); `/aw-orca-review` finds the
  installed Orca version on Linux through `orca --version` when there is no macOS app bundle.
- `/aw-setup` writes the "Orchestration" section, `WF_PORTS` and asks for max workers without Orca too: the subagent
  coordinator uses them.
- `merge-pr.sh prep` no longer readies a dirty worktree: uncommitted changes or untracked, not-ignored files in the PR
  worktree are NOT READY before anything is merged or pushed (a setup-made lockfile is allowed: new setting
  `WF_DIRTY_OK_GLOBS`, default `package-lock.json`), and so is a verify that changes a tracked file. Its CI settle
  guard reads a workflow's `on:` block (quoted and flow forms, `pull_request_target` from the base branch), does not
  wait for check names a changed workflow dropped, and survives a broken `prep-seen` time.
- The guard hook lets a help call through (`gh pr create --help`, `gh issue comment 5 -h`, `gh pr merge 5 --help && …`)
  instead of blocking it as the real command; a help word gh reads as a flag value (`--title --help`) or after `--`
  is still checked. A help word counts only after plain words: a redirect, variable or glob before it (zsh
  `--title x >! --help`, `-t x >/dev/null --help`) makes the call checked as the real command.
- The guard hook resolves a `--body-file` path built from a variable (`S=/dir; gh issue edit 5 --body-file $S/b.md`,
  `~/b.md`, a relative path after `cd`) and runs its checks on that file, so an empty one no longer wipes the body;
  a path it cannot resolve (`$(mktemp)`, an unset variable) is refused with a hint to use a literal path.
- The guard hook checks `gh pr create|edit` and `gh issue comment|edit|create` also when a flag sits before or
  between the command group and the subcommand (`gh pr -R owner/repo create`, `gh -R owner/repo issue comment`), and
  for the aliases `gh pr new` and `gh issue new`; before, those spellings skipped every check.
- `decide.sh status` marks an answer it cuts at 1000 characters (`… (cut: …)`), and the coordinator reads the full one
  before it resolves. `decide.sh resolve` stops with exit 1 when it cannot read the issue's labels (it used to go on
  as if the issue were not on hold); `resume` stops on a closed issue, counts characters (not bytes) for the log and
  the 20000 cut, and says when the log it prints was created by this run. The board contract's Options line is read
  from visible text only, and the fog wording of the Phases table is corrected.
- `merge-pr.sh prep` runs `wf_verify` on every head it has not verified itself, also a pushed head that is up to date
  with the base (it printed `ready` for it unverified); a rerun on the same commit skips it.
- `merge-pr.sh prep` waits (exit 2) on a fresh head that misses a check the old head had (by name), or that has no check
  yet although a committed workflow runs on `pull_request`, instead of reading it as a pass.
- `rounds.sh delta … skipped` is refused on a fix round without `FIXED` (`rounds.sh fixed` first), and prep's text for
  such a round names both next steps plan.sh routes to.

## [1.0.0] - 2026-11-28

### Breaking

- Every skill has a new name that starts with `aw-` (type `/aw-` to list them). The old names are gone; the map is
  in [compat/renames](compat/renames), and `install.sh` prints it once when it relinks an older install.
- The shared scripts moved to `bin/` and are reached as `~/.claude/agent-workflow/bin/<script>`. The old script
  paths keep working for one release through [compat/](compat/README.md); project files and hooks that name them
  should move to the new paths.
- `CLAUDE_CONFIG_DIR` other than `~/.claude` is not supported: `install.sh` (also `--check`) warns, because the
  hooks and script paths assume `~/.claude`.

### Added

- `/aw-coordinate` without Orca: with no `orca` on PATH (or the word `subagents` in the input) it runs in
  subagent mode instead of stopping. It screens and batches the issues, runs each stage as a Claude Code background
  subagent in a git worktree of its own (up to `WF_MAX_WORKERS` at once), parks on decision requests, routes the
  review through `/code-review` and merges. The rules both modes follow moved into
  [reference/coordination.md](reference/coordination.md).
- `install.sh --update`: refuses local changes, runs `git pull --ff-only`, reruns the install only when a skill
  was added, renamed or removed or `install.sh` changed, prints the version jump or the new commits and the new
  Breaking entries, and reminds you to restart open sessions.
- Supported Orca version: `ORCA_MIN` and `ORCA_TESTED` in `bin/lib.sh`. `install.sh --check` and the
  `/aw-coordinate` preflight warn when the installed Orca is older than `ORCA_MIN`; they never block.
- `install.sh --check` also reports a `gh` older than `GH_MIN` of `bin/lib.sh` (the first release with
  `gh issue comment --attach`),
  `bash`, optional `shellcheck`, and whether `/code-review`, `ui-canvas` and Impeccable are installed.
- Linux: `install.sh --proto-agent` installs a `systemd --user` unit that restarts the prototype preview servers
  at login, as the LaunchAgent does on macOS.
- The installed revision is recorded as `WF_INSTALLED_REV` in the settings file.
- The stage skills resume a parked issue without Orca (`decide.sh resume`), and `/aw-coordinate` stops cleanly
  with the manual path when there is no `orca`.
- Project profile: long sections can move to their own file, with a size budget and a template version check
  (`settings.sh profile`).
- Board client contract v1 in [docs/contract.md](docs/contract.md): every string a board client such as Tandem
  reads or writes, with golden fixtures in `docs/contract-fixtures/` generated from the real writers. The label
  `on-hold` now holds an issue (no stage starts, no answer is taken, no merge; it is in the default
  `WF_HOLD_LABELS`), and an issue routed as fog gets the label `needs-direction`.
- `test.sh` runs every suite; CI runs it on macOS (bash 3.2) and ubuntu.
- `WF_PR_ATTRIBUTION=off` drops the attribution line the guard hook requires in a PR body.

### Changed

- The README is rewritten for someone new: a walkthrough of a first issue, requirements per platform, what works
  without and with Orca, Orca setup, Updating and Troubleshooting. The full vocabulary moved to
  [docs/vocabulary.md](docs/vocabulary.md).
- The interactive `install.sh` describes each global rule in one line before it asks, with `needs:` where a rule
  names an optional skill (`global/rules.txt`).
- Skill steps that use an optional skill (`/gh-inbox-dispatcher`, `/ui-canvas`, Impeccable,
  `harvesting-session-knowledge`) say what to do when it is not installed.
- `install.sh` warns when the default, strong or fast model tier is set to a full model ID: subagents of these
  tiers need a Claude Code alias. The heavy tier takes either.

### Fixed

- `install.sh`: the retired Orca update check is removed without touching a hook of yours in the same group, and
  its path elsewhere in `settings.json` no longer causes a jq error or switches the maintainer mode on.
- A digest cap with two units (`WF_DIGEST_CAP=1h30m`) no longer prints a bash error; the 2h default applies.
