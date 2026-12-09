# Releasing

For the maintainer (or a coordinator acting for them). A release is a semver tag on `main` plus its section in
[CHANGELOG.md](../CHANGELOG.md). Users get it with `bash install.sh --update`, which prints the version jump and the
new **Breaking** entries. Creating a tag or a GitHub release is outward-facing: it is the maintainer's call, an agent
does it only when told to.

## Version numbers

`vMAJOR.MINOR.PATCH`, judged from the side of someone who installed the skills:

| Bump | When | Examples |
|---|---|---|
| major | something they rely on is gone or means something else, and they must act | a skill, script path, setting, label or comment marker renamed or removed; a profile template change that needs a migration; a higher `ORCA_MIN` or `GH_MIN` |
| minor | something new, nothing to do | a new skill, flag, setting or check |
| patch | fixes and wording | a bug fix, a clearer skill step |

Every change that makes the bump major has an entry under `### Breaking` that says what to do.

## While working

Each PR that changes what a user sees adds a line to `## [Unreleased]` in `CHANGELOG.md`, in the section it belongs
to (`Breaking`, `Added`, `Changed`, `Fixed`, `Removed`). Internal refactors and test changes do not. `.gitattributes`
gives `CHANGELOG.md` git's `union` driver, which keeps the added lines of both sides, so parallel PRs that each add a
line merge cleanly in a local `git merge` (it can leave a subsection heading twice; step 4 of the release cleans that
up). GitHub's own merge ignores the driver: two lines added at the same spot show the PR as conflicting there until
`merge-pr.sh prep` pushes the union-merged head.

## Supported tool versions

They live in `bin/lib.sh`, nowhere else:

- `ORCA_TESTED` is read from `skills/aw-orca-review/snapshot/version`; `/aw-orca-review` moves it when it reviews a
  new Orca version.
- `ORCA_MIN` is the oldest Orca the workflow works with. `/aw-orca-review` raises it when an applied change relies
  on behaviour older versions lack. Below it `install.sh --check` and the `/aw-coordinate` preflight warn.
- `GH_MIN` is the oldest `gh` that has every flag the skills use (today the release that added
  `gh issue comment --attach`).

Raising `ORCA_MIN` or `GH_MIN` is a Breaking entry. The README and the other docs name the constants, never the
numbers (`.claude/test-docs.sh` checks them), also in `CHANGELOG.md`: log a raised minimum as "`ORCA_MIN` raised".

`bash install.sh --dev` also links `/aw-orca-review` (maintainer only, run by hand after an Orca update): it reviews
the new version against this workflow and asks before it changes anything. Users get the result through
`install.sh --update`.

## When a release is due

When `## [Unreleased]` has entries and the merges of a run are done, at the run's end (the profile's
"Orchestration" says who asks). A **Breaking** entry is released in the same run, so `install.sh --update` can print it;
otherwise a release can wait for more entries, but not across runs without a reason.

## Cutting a release

`bin/release.sh` does it, from a clean, up-to-date checkout of `main` (the main checkout). Dry run first:

```sh
bash bin/release.sh --dry-run             # checks, the proposed version and why, the notes; changes nothing
bash bin/release.sh                       # the release
bash bin/release.sh --bump major          # or --version X.Y.Z: overrides the proposal
```

It refuses (every reason listed) on another branch, a dirty tree, a branch behind or ahead of `origin`, CI on HEAD
red, running or absent, an empty Unreleased section, an existing tag, and what this repo's `wf_release_check` in
`.claude/issue-workflow.sh` refuses (here: an Orca newer than `ORCA_TESTED`, run `/aw-orca-review` first). Then:

1. It proposes the version from the Unreleased section with the table above (any `Breaking` entry: major; `Added`,
   `Changed`, `Deprecated`, `Removed`: minor; `Fixed`, `Security` only: patch). The first release is `1.0.0`. The
   proposal reads headings, not content: a removal without a `Breaking` entry stays minor, so check the table and
   override when an entry is filed under the wrong heading (better: fix the entry first).
2. It renames `## [Unreleased]` to `## [X.Y.Z] - YYYY-MM-DD` (today) under a new, empty `## [Unreleased]`, with
   `### Breaking` first, a subsection heading that appears twice (left by the `union` merge) merged, a line that
   appears twice dropped and empty subsections removed (`bin/changelog.py cut`).
   An open pull request that added a line under the old `## [Unreleased]` gets it moved under `## [X.Y.Z]` when it
   merges `main` (cleanly, without a conflict): `merge-pr.sh prep` refuses it then, and its fix moves the line back
   under `## [Unreleased]`.
3. It commits `chore(release): vX.Y.Z`, pushes it to `main` and waits for its CI to turn green. A job GitHub dropped
   from the queue without a runner (a runner-less cancel: cancelled, no runner, no steps, 10+ min queued, in a run that
   concluded failure, read from the jobs API) is no test failure: the wait reruns that run once (`gh run rerun <run> --failed`, while it is on attempt 1)
   and goes on; dropped again, it stops and names the command. The check of HEAD before a cut names it the same way.
4. It tags that commit `vX.Y.Z` (annotated), pushes the tag and creates the GitHub release with the section as notes.
   It prints the release URL.

A run that stopped half-way (CI red or cancelled on the release commit, a failed push) resumes when rerun while HEAD is
still the release commit: it tags it once its CI is green, pushes a tag that is only local and creates a missing
GitHub release. A workflow that skips CHANGELOG-only commits shows no run: rerun with `--no-ci`. A minimum that went
up since the last release (`ORCA_MIN`, `GH_MIN`) needs its Breaking entry before the release: the script does not
check that.

### Finishing by hand

When commits landed after an untagged release commit (a fix for its red CI, a merged PR), the script refuses: which
commit gets the tag is a choice. `R` is the release commit (`git log --grep 'chore(release): vX.Y.Z'`):

- Tag `R` when its CI is green or the failure was a flake (re-run it first). Later commits go into the next release.
- Tag a later green commit `C` instead when `R` is broken: the commits in `git log R..C` then ship as vX.Y.Z, so each
  user-visible one needs its line under `## [X.Y.Z]`, not under Unreleased (`Changelog: released-edit` on its PR).

```sh
git tag -a vX.Y.Z -m "vX.Y.Z" <R or C> && git push origin vX.Y.Z
python3 bin/changelog.py notes CHANGELOG.md X.Y.Z >/tmp/notes.md
gh release create vX.Y.Z --verify-tag --title "vX.Y.Z" --notes-file /tmp/notes.md
```

Afterwards, check it the way a user gets it, in a throwaway clone and config dir (never against the real `~/.claude`):

```sh
d=$(mktemp -d) && git clone -q https://github.com/juwues/agent-workflow.git "$d/aw"
git -C "$d/aw" describe --tags --match 'v[0-9]*'     # prints vX.Y.Z
CLAUDE_CONFIG_DIR="$d/claude" bash "$d/aw/install.sh" --check
```

A wrong tag that was already pushed is not moved: fix forward with a patch release.
