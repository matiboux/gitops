# Matiboux Gitops

GitHub actions to promote a commit from one environment to the next (for example `dev`, `staging`, `production`) from a "Run workflow" button, and optionally to merge pull requests from a comment.

| Action | Does |
| :----- | :--- |
| `matiboux/gitops/plan@v1` | Checks the user's role and lists what would be promoted. Changes nothing. |
| `matiboux/gitops/promote@v1` | Moves the environment's branch, or creates its tag. |
| `matiboux/gitops/merge@v1` | Optional: merges a pull request on a `/merge` comment. |

Your own checks run between the two, on the exact commit being promoted.


## Usage

1. Copy [`examples/promotion.json`](examples/promotion.json) to `.github/promotion.json`.
2. Copy [`examples/promote.yml`](examples/promote.yml) to `.github/workflows/promote.yml`.
3. Make your `check.yml` callable with a `ref` input that its checkouts use, or remove the `check` job.
4. Trigger your deployments on pushes to the environment branches or tags.
5. Do the setup below.


## Setup

Once per repository, by an admin:

1. Create a GitHub App, without webhook, with repository permissions "Contents" and "Workflows" set to "Read and write". Install it on the repository and generate a private key. One app can serve several repositories.
2. Protect the environment branches with two rulesets: one that blocks deletions and force pushes, without the app in its bypass list, and one that requires pull requests, where the app is in the bypass list with "Always allow".
3. Create a GitHub environment named `promotion`, restrict its deployment branches to the default branch, and add the variable `PROMOTION_APP_CLIENT_ID` and the secret `PROMOTION_APP_PRIVATE_KEY`.

The app skips every rule of the second ruleset, and the restriction of step 3 is what keeps other branches from using its key. If the app could bypass the deletion rule, a merge made with it would delete the source branch when the repository deletes merged branches.

The environment branches must be part of the history of the source branch. If they have their own merge commits, first merge them back into the source branch with a merge commit.


## Configuration

`.github/promotion.json`:

| Key | Meaning |
| :-- | :------ |
| `source` | `name` and `branch` where changes are merged. |
| `environments` | Promotion targets, in order. Each takes from the previous one, the first from the source. Each has a `name` and either a `branch` or a `tag`. |
| `method` | How branches move: `fast-forward` (default) or `merge` (a merge commit per promotion). Can be set per environment. |
| `allowedRoles` | Repository roles allowed to promote. Default: `admin`, `maintain`. |

For tag releases:

```json
"environments": [
  { "name": "staging", "tag": "v{version}-rc.{n}" },
  { "name": "production", "tag": "v{version}" }
]
```

An environment without `{n}` can also list `aliases`, such as `"v{major}"`: tags moved to each release that is the latest of its major version. With `"v{major}.{minor}"`, the latest of its minor version.

`{version}` is `X.Y.Z` and `{n}` the release candidate number. The version input accepts `X.Y.Z`, or `patch` (default), `minor` or `major` to take the next one after the latest release. GitHub releases are not created.


## Without an app

Set `use-workflow-token: 'true'` on `promote` or `merge` and give the job `contents: write`. Use it only when no branch rule blocks the push and nothing has to be triggered by it, as for tag releases without deployment.


## Merge command

Optional. Copy [`examples/merge-command.yml`](examples/merge-command.yml) to `.github/workflows/merge-command.yml` and do the setup above. Admins and maintainers (`allowedRoles`) can then comment `/merge` on a pull request.

- From the default branch or an environment branch (promotion, synchronization): merge commit.
- From any other branch: squash merge, or merge commit if squash is disabled.

The pull request must be ready to merge: approved as the rules require, checks passing, no conflict. The command never uses the app's bypass to skip these.


## Releases of this repository

Run the [Release workflow](.github/workflows/release.yml). It tags `main` as `vX.Y.Z` and moves `vX` and `vX.Y` to it. Use `@v1` to get fixes and features, `@v1.2` to get fixes only, or `@v1.2.0` to stay on a version.


## Hotfixes

Merge the fix in the source branch and promote it. If the source branch has changes that cannot be released yet, cherry-pick the fix into the environment branch with a PR, then merge that branch back into the earlier ones with a merge commit. Promotions to the fixed branch are refused until then.


## Development

```sh
bash tests/check_promotion.sh
bash tests/check_role.sh
bash tests/check_merge.sh
```
