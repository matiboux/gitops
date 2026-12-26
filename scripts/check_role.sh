#!/usr/bin/env bash
# Fail unless the user's role on the repository is allowed to promote.
#
# Requires: ACTOR, GITHUB_REPOSITORY, GH_TOKEN

set -euo pipefail

CONFIG="${PROMOTION_CONFIG:-.github/promotion.json}"

[ -f "${CONFIG}" ] || {
	echo "::error::Config file '${CONFIG}' not found"
	exit 1
}

role="$(gh api "repos/${GITHUB_REPOSITORY}/collaborators/${ACTOR}/permission" --jq .role_name)"

if ! jq -e --arg role "${role}" '.allowedRoles // ["admin", "maintain"] | index($role)' "${CONFIG}" >/dev/null; then
	echo "::error::${ACTOR} has role '${role}', which is not allowed to promote"
	exit 1
fi
