# Inkpad development

- For new features and fixes, use a separate T3 worktree based on the latest
  `origin/develop`. Explicitly select this base even if GitHub defaults to main.
  Stay in the assigned worktree. Coordinate overlapping edits before starting,
  especially in shared views, models and the Xcode project.
- Keep the Xcode project committed and consistent with project.yml. Avoid
  unrelated regeneration. The MacBook must be able to pull and run in Xcode.
- Run simulator tests through `./scripts/test-ios` (all UI tests),
  `./scripts/test-ios --only ToolbarUITests` (example subset) or
  `./scripts/test-ios --model` (notebook model harness). Wait for the shared
  lock. Never bypass it, remove the lock file, target "booted", clean global
  caches or stop, erase or delete shared simulators. Use worktree-local build
  outputs and unique temporary paths for standalone host harnesses.
- When authorized to publish, push only the assigned branch and open a PR
  against develop. Include the tested commit, checks passed, failed or skipped,
  overlapping changes and a short iPad checklist. Leave merging to the
  integration thread. Never force-push shared branches.
- In the integration thread, follow docs/workflow.md. Merge one PR at a time
  when authorized. Preserve both features when resolving conflicts. Require
  explicit user approval of the tested revision before promoting to main.
