# blaxel-ai/.github

Org-wide GitHub files for blaxel-ai.

## Workflows required by org rulesets

| Workflow | Required by | What it checks |
| --- | --- | --- |
| [verify-actions-lock.yml](.github/workflows/verify-actions-lock.yml) | org ruleset "Verify actions lockfile" | `.github/workflows/actions.lock` matches the workflows of the repo it runs in |

This repo is public on purpose: a workflow required by an org ruleset must live in a repo at least as visible as the repos it runs in, and some target repos are public.

If the check fails in your repo, run `gh actions-lock` (install: `gh extension install github/gh-actions-lock`) and commit the lockfile.

## Reusable workflows

### deploy-to-dev.yml

Adding the `deploy-to-dev` label to a pull request merges its branch into `develop` and runs the dev build there. Every later push to that pull request does it again, so dev keeps running the latest code. The result is commented on the pull request, and the label becomes `on-develop` (build passed) or `develop-ci-failed`.

Safety: forks are refused, only people with write access can trigger it (bots cannot), the pull request's code is only git-merged and never run by the job, and a push that changes deploy code (`.github/`, `scripts/`, Makefiles) needs the label again.

To adopt it, add `.github/workflows/deploy-to-dev.yml` to your repo:

```yaml
name: Deploy to dev

on:
  pull_request_target:
    types: [labeled, synchronize]

permissions: {}

jobs:
  deploy-to-dev:
    permissions:
      contents: write       # push develop
      pull-requests: write  # comment and edit labels
      actions: write        # start the develop workflows
    uses: blaxel-ai/.github/.github/workflows/deploy-to-dev.yml@main
    with:
      # What a push to develop runs, one workflow per line:
      #   "a.yml -f key=value"  dispatch inputs
      #   "a.yml > b.yml"       a.yml dispatches b.yml itself (a deploy)
      #   "a.yml then b.yml"    b.yml runs on workflow_run after a.yml: this
      #                         workflow dispatches it after a green a.yml,
      #                         with -f upstream_run=<a.yml run id>
      #   b.yml's run-name must contain "[run <a.yml run id>]" either way
      dev-workflows: release.yml
      # Optional: paths a push may not bring to develop without a fresh label
      # (grep -E). Default: '^\.github/|^scripts/|(^|/)Makefile$|\.mk$'
      # deploy-code-paths: '^\.github/|^deploy/'
```

Then:

- Create the labels `deploy-to-dev`, `on-develop` and `develop-ci-failed` in the repo.
- Each workflow in `dev-workflows` needs `workflow_dispatch:` in its `on:` block.
- A `then` workflow also needs `workflow_dispatch:` with an `upstream_run` input. A run the workflow token starts fires no `workflow_run`, so it must read the commit and artifacts from that run, and accept it only from a green run of the upstream workflow on `develop`.
- Run `gh actions-lock` and commit `.github/workflows/actions.lock`.
- It only works once the caller is on the default branch: `pull_request_target` runs the default branch's copy.

Tests: `.github/tests/deploy-to-dev.sh` (needs git, yq, python3) runs the workflow's steps against scratch git repos with a stubbed `gh`.
