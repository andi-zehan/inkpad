# Inkpad on two Macs

## Set up once

1. Create develop on GitHub from main. Squash merge the workflow setup PR into
   develop before starting new worktrees. Existing worktrees do not inherit
   the runner automatically. Coordinate with their owners to bring in develop
   before testing and retarget their PRs individually after reviewing the diff.
2. Keep main as the default. In GitHub repository settings allow squash and
   merge commits. For main and develop, where supported, require PRs and block
   deletion and force pushes. Keep automatic head branch deletion off to
   preserve develop. Require CI checks only once they actually run.
   Local test reports and iPad approval are manual checks.
3. On the MacBook, finish or stash local edits. In Xcode choose **Integrate →
   Fetch Changes**. Open **Source Control → Repositories**, expand **Remotes →
   origin**, and switch to develop, creating the tracking branch if prompted.
   Select the Inkpad scheme and connected iPad. Keep this checkout clean.

## Start a feature on the mini

Choose a new T3 worktree from origin/develop for each independent change.
Give each shared file one owner at a time. Example thread prompt:

> Implement [feature]. Follow AGENTS.md, run the relevant checks, push your
> branch and open a PR into develop. Include an iPad checklist. Do not merge.

The mini needs Python 3, Xcode and an installed iOS simulator runtime. The
runner reuses the iPad named Inkpad Automated or creates an M5 13-inch iPad
Pro on first use. All worktrees under the same macOS account share a file lock
in ~/.local/state/inkpad. The file stays on disk when idle. Tests share device
state. Use test data only. Results are in .build/DerivedData/Logs/Test.
The lock only covers callers of the runner.

## Integrate a batch

Use one T3 integration thread. Example prompt:

> Review PRs [numbers] into develop. Update each branch from the latest
> develop, resolve conflicts with the feature owner, run relevant checks and
> squash merge passing PRs one at a time. Stop on unresolved failures. Run
> ./scripts/test-ios --model and ./scripts/test-ios on the combined revision.
> Report its SHA and iPad checklist. Hold further merges while I test.
> Leave main untouched.

Feature work can continue while develop is frozen. If a fix is needed, merge
it via another PR, rerun affected checks and issue a new candidate SHA.

## Test and release

On the MacBook confirm develop is selected, choose **Integrate → Pull** from
origin/develop, verify the latest commit in Xcode history matches the reported
SHA, then press **⌘R**. Test the checklist. Use disposable notebooks for
storage changes because builds can share the same app data on the iPad.

Tell the integration thread which revision passed, for example:

> I tested develop at [SHA] on iPad. Verify develop still points there and
> contains current main. If either check fails, stop and report. Open a PR
> from develop to main and merge that exact head using a merge commit.
> Keep develop and resume integration.

Verify the head again at merge time and confirm the resulting main tree
matches the tested tree. If main has an independent hotfix, bring it back
into develop and retest before release. After a normal release, sync the main
merge commit back into develop before the next batch to preserve ancestry.
