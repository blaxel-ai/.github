# blaxel-ai/.github

Org-wide GitHub files for blaxel-ai.

## Workflows required by org rulesets

| Workflow | Required by | What it checks |
| --- | --- | --- |
| [verify-actions-lock.yml](.github/workflows/verify-actions-lock.yml) | org ruleset "Verify actions lockfile" | `.github/workflows/actions.lock` matches the workflows of the repo it runs in |

This repo is public on purpose: a workflow required by an org ruleset must live in a repo at least as visible as the repos it runs in, and some target repos are public.

If the check fails in your repo, run `gh actions-lock` (install: `gh extension install github/gh-actions-lock`) and commit the lockfile.
