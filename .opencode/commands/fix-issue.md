---
description: Fix a GitHub issue and open a draft pull request
agent: build
---

Fix issue #$ARGUMENTS.

1. Read the issue and its comments with
   `gh issue view $ARGUMENTS --comments`.
2. Read the repository guidance (`AGENTS.md` when present, otherwise
   `docs/CONTRIBUTING.md` and `docs/DEVELOPMENT.md`).
3. Determine the default branch with
   `gh repo view --json defaultBranchRef -q .defaultBranchRef.name` and create
   `opencode/fix-$ARGUMENTS-<short-kebab-slug>` from `origin/<default-branch>`.
4. Implement a focused fix and add a regression test.
5. Run `cargo fmt --all`,
   `cargo clippy --workspace --all-targets --all-features -- -D warnings`, and
   the relevant `cargo test` targets. If the repository has no `Cargo.toml`
   (it is the cargo-generate template), skip the cargo commands and state that
   the change is template-only.
6. Commit with `fix: ...` and open a draft pull request whose body includes
   `Closes #$ARGUMENTS`, a summary, tests run, and risks.
7. Never push to the default branch, force-push, merge, or close anything. If
   the issue is not actionable, comment on it with your findings instead of
   opening a PR.
