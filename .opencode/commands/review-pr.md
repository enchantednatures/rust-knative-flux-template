---
description: Review a pull request without changing code
agent: reviewer
---

Review pull request #$ARGUMENTS.

Read the PR title, description, and diff with `gh pr view $ARGUMENTS` and
`gh pr diff $ARGUMENTS`. Read the working tree for surrounding context (it may
be the base branch or the PR branch, depending on the trigger). Follow the
repository's `AGENTS.md` when present; otherwise read `docs/CONTRIBUTING.md`.

Focus on:

- Correctness, regressions, and edge cases
- Security, secret handling, and unsafe input
- Error handling, observability, and resource cleanup
- Tests: missing cases, weak assertions, or behavior that cannot be tested
- Consistency with the existing architecture and feature gates

Rules:

- Do not edit files, commit, push, merge, close, or approve anything.
- Post one comment review with
  `gh pr review $ARGUMENTS --comment --body-file -` and a here-document. Do not
  create temporary files.
- Put the marker `<!-- opencode-review -->` at the end of the review body.
- Lead with a one-line verdict, then findings ordered by severity with
  `file:line` references. If there is nothing substantive, say so in one line.
