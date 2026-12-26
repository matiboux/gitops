# Matiboux Gitops

GitHub actions to promote a commit from one environment to the next (for example `dev`, `staging`, `production`) from a "Run workflow" button.

| Action | Does |
| :----- | :--- |
| `matiboux/gitops/plan@v1` | Checks the user's role and lists what would be promoted. Changes nothing. |
| `matiboux/gitops/promote@v1` | Moves the environment's branch, or creates its tag. |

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
2. In the ruleset protecting the environment branches, add the app to the bypass list with "Always allow".
3. Create a GitHub environment named `promotion`, restrict its deployment branches to the default branch, and add the variable `PROMOTION_APP_CLIENT_ID` and the secret `PROMOTION_APP_PRIVATE_KEY`.

The app skips every rule of that ruleset, and the restriction of step 3 is what keeps other branches from using its key.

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

`{version}` is `X.Y.Z` and `{n}` the release candidate number. The version input accepts `X.Y.Z`, or `patch` (default), `minor` or `major` to take the next one after the latest release. GitHub releases are not created.


## Hotfixes

Merge the fix in the source branch and promote it. If the source branch has changes that cannot be released yet, cherry-pick the fix into the environment branch with a PR, then merge that branch back into the earlier ones with a merge commit. Promotions to the fixed branch are refused until then.


## Development

```sh
bash tests/check_promotion.sh
bash tests/check_role.sh
```
