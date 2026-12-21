# OpenCode AI Workflows

The optional `feature_opencode_ci` prompt adds AI workflows that run on the
GitHub Actions runner inside the cluster. The same repository command templates
work locally in the OpenCode TUI.

## What runs where

```
GitHub event (workflow_dispatch / pull_request / /oc comment)
        │
        ▼
Actions job targets the ARC scale set
        │
        ▼
Ephemeral runner pod starts in actions-runner-system
        │
        ├─ checkout
        ├─ install OpenCode CLI + GitHub CLI
        ├─ expand .opencode/commands/<template>.md
        └─ opencode run --standalone --auto --archived --model <model>
                 │
                 ├─ review comment on a PR
                 └─ branch, push, and draft PR
```

The runner polls GitHub outbound, so no ingress, Service, or persistent
OpenCode server is required. The pod scales back to zero after the job.

When `feature_gha_runner` is disabled, the workflow still works but runs on
`ubuntu-latest`; only the self-hosted label makes it run inside the cluster.

## Templates

| Workflow dispatch choice | `/oc` form | Agent | Result |
| --- | --- | --- | --- |
| `review-pr` | `/oc review-pr 123` | `reviewer` | One PR review comment; cannot push |
| `implement-feature` | `/oc implement-feature add a widget` | `build` | Branch, push, draft PR |
| `fix-issue` | `/oc fix-issue 42` | `build` | Branch, push, draft PR with `Closes #42` |
| — | `/oc <free-form request>` | `build` | Reply, or a branch/PR when the request asks for code |

The command files live in `.opencode/commands/`. They use `$ARGUMENTS` only;
the CI wrapper (`scripts/opencode-command.sh`) does not implement positional
`$1`/`$2` placeholders or `!` shell blocks. The TUI still supports those
natively. Keep CI templates to plain prompt text.

The reviewer agent (`.opencode/agents/reviewer.md`) is read-only: shell is
allowlisted to `gh pr view/diff/review`, `git diff/log/show`, and `rg`; edits,
pushes, merges, closes, and network fetches are denied, so an automatic review
cannot change the branch.

## Triggers

- **Manual:** Actions → **OpenCode** → **Run workflow**. Pick a template, enter
  a PR number, issue number, or feature description, and optionally override
  the model.
- **Automatic review:** same-repo PRs on `opened`, `synchronize`, `reopened`,
  and `ready_for_review`. Drafts, fork PRs, `opencode/*` branches, and PRs
  labeled `no-ai-review` are skipped. Set the `OPENCODE_AUTO_REVIEW` repository
  variable to `false` to disable automatic reviews globally.
- **Comments:** `/oc` or `/opencode` on a PR, review thread, or issue.
  Only owners, members, and collaborators can trigger write runs. `/oc` on a
  PR checks out the PR branch and pushes changes to it; `/oc` on an issue can
  open a new draft PR. Fork PRs are rejected for write comments; use the
  `review-pr` manual template instead.

## Required secrets

| Secret | Used by | Purpose |
| --- | --- | --- |
| `OPENCODE_API_KEY` | All jobs | Model provider key. For the default model this must be an OpenCode Go key. |
| `OPENCODE_GITHUB_TOKEN` | Write jobs and `/oc` | Fine-grained PAT used for checkout, push, and PR/issue writes. |

Review jobs use the workflow's `GITHUB_TOKEN` with `contents: read`,
`pull-requests: write`, and `issues: write`. They never receive the PAT.

Set the secrets with:

```bash
gh secret set OPENCODE_API_KEY
gh secret set OPENCODE_GITHUB_TOKEN
```

### Fine-grained PAT

Repository access: only this repository.

| Permission | Access |
| --- | --- |
| Contents | Read and write |
| Pull requests | Read and write |
| Issues | Read and write |
| Actions | Read |
| Workflows | Read and write (only if the agent may edit `.github/workflows/`) |
| Metadata | Read (implicit) |

Use an expiry and rotate it. The PAT is used by `actions/checkout` and `gh`, so
PRs created by the agent trigger CI normally (unlike `GITHUB_TOKEN` pushes).
The PAT owner is the comment/PR author visible on GitHub.

Protect the default branch with a pull-request requirement and status checks.
The templates forbid pushing to the default branch, but branch protection is
the hard guard.

### Commit identity

Write jobs and `/oc` runs commit as the owner of `OPENCODE_GITHUB_TOKEN` by
default (the token owner's name and GitHub noreply address, resolved with
`GET /user`), so commits are attributed to that account rather than an
unrelated GitHub user. Override the identity with the `OPENCODE_GIT_NAME` and
`OPENCODE_GIT_EMAIL` repository variables, or with environment variables of the
same names on a manual run. Read-only review jobs do not commit; if `/user` is
unavailable they fall back to the repository owner identity.

## Model

The default is `opencode-go/deepseek-v4.1-flash`, rendered from the
`opencode_model` prompt. Override it without editing the workflow by setting
the `OPENCODE_MODEL` repository variable, or per run with the `model` input.
A command file can also set `model:` in its frontmatter; the explicit
`model` input wins, then the command frontmatter, then the default.

The workflow pins the CLI version with the `opencode_version` prompt (default
`2.4.4`) and installs it from `https://opencode.ai/v2/install`. No Node.js is
required on the runner.

## Local use

The same templates work in the TUI:

```text
/review-pr 123
/implement-feature add a health check for the cache
/fix-issue 42
```

Preview the prompt the CI will send:

```bash
bash scripts/opencode-command.sh --print review-pr 123
```

Run a template locally with the default credentials:

```bash
bash scripts/opencode-command.sh --exec review-pr 123
```

`--exec` forwards the command's `agent` and `model` frontmatter to
`opencode run --standalone --auto --archived`.

## Cost and safety

- Reviews use a read-only token for repository contents and a read-only agent;
  they can post a review comment but cannot push code. Automatic reviews are
  skipped for draft, fork, and `opencode/*` PRs.
- Write jobs run only from a manual dispatch or a maintainer `/oc` comment.
- `timeout-minutes` is 20 for reviews, 45 for comments, and 90 for
  implementation.
- `OPENCODE_API_KEY` and the PAT are available to the agent process. A
  prompt-injected agent could read them. Keep write triggers maintainer-only,
  use a low-budget model key, and consider a network policy that limits runner
  egress if the cluster is shared.
- The AI opens **draft** PRs. Review and promote them like any other change.
- AI comments contain `<!-- opencode -->` markers, and AI branches start with
  `opencode/`, which prevents comment/review loops.

## Troubleshooting

| Symptom | Check |
| --- | --- |
| Job stays queued | The `runs-on` label must match the ARC scale set (`<project>-runner` for generated projects, or the scale set name in this template). `kubectl get autoscalingrunnersets -n actions-runner-system`. |
| `OPENCODE_API_KEY is not set` | Add the repository secret; the key must authorize the selected model. |
| `OPENCODE_GITHUB_TOKEN is required` | Add the fine-grained PAT for write templates and `/oc`. |
| `opencode: command not found` | The install step failed; check its log and the `opencode_version` value. |
| `gh: command not found` or auth errors | The action installs `gh`; check the install log and `GH_TOKEN`. Set `GH_VERSION` if the runner is rate-limited by the GitHub release API. |
| Review comment not posted | The reviewer agent must run `gh pr review <n> --comment`; check the job log for a permissions or rate-limit error. |
| `no PR URL in the log` | The implementation template did not push/open a PR. Check the log for a failed `cargo` step, branch conflict, or PAT permission. |
| Auto-review did not run | Draft, fork, `opencode/*` branch, `no-ai-review` label, or `OPENCODE_AUTO_REVIEW=false`. |

## Files

```
.github/
├── actions/opencode-run/action.yml     # install tools + run a template
└── workflows/
    └── opencode.yaml                   # rendered workflow
.opencode/
├── agents/reviewer.md                  # read-only review agent
└── commands/
    ├── review-pr.md
    ├── implement-feature.md
    └── fix-issue.md
scripts/
├── install-gh.sh                        # install the GitHub CLI when missing
├── opencode-command.sh                 # expand a command template
└── test-opencode-command.sh            # wrapper checks
docs/OPENCODE_CI.md                     # this guide
```
