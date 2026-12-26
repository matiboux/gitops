#!/usr/bin/env bash
# Merge a pull request, with the method that fits its source branch.
#
# Requires: PR_NUMBER, GITHUB_REPOSITORY, GH_TOKEN (to read the state of the pull
# request). MERGE_TOKEN (default: GH_TOKEN) is used to merge it.
#
# A pull request from the default branch or an environment branch (promotion,
# synchronization) gets a merge commit. Others are squashed, unless disabled.
#
# Prints a one-line result on stdout. Exits with an error if nothing was merged.

set -euo pipefail

CONFIG="${PROMOTION_CONFIG:-.github/promotion.json}"
RETRY_DELAY="${RETRY_DELAY:-5}"

refuse() {
	echo "Not merged: $*"
	exit 1
}

pr_field() {
	jq -r "$1" <<<"${pr}"
}

# GitHub computes the merge state in the background, so it may take a few tries
for _ in 1 2 3 4 5 6; do
	pr="$(gh pr view "${PR_NUMBER}" --repo "${GITHUB_REPOSITORY}" --json \
		state,isDraft,mergeStateStatus,reviewDecision,headRefName,headRefOid,isCrossRepository)"
	[ "$(pr_field .mergeStateStatus)" = 'UNKNOWN' ] || break
	sleep "${RETRY_DELAY}"
done

[ "$(pr_field .state)" = 'OPEN' ] || refuse 'the pull request is not open.'
[ "$(pr_field .isDraft)" = 'false' ] || refuse 'the pull request is a draft.'
case "$(pr_field .reviewDecision)" in
	CHANGES_REQUESTED) refuse 'changes were requested.' ;;
	REVIEW_REQUIRED) refuse 'an approving review is required.' ;;
esac
# Checked here because an app allowed to bypass the rules would ignore them
status="$(pr_field .mergeStateStatus)"
case "${status}" in
	CLEAN | HAS_HOOKS) ;;
	*) refuse "GitHub reports it as not ready to merge (${status}). Check conflicts, checks, reviews and unresolved conversations." ;;
esac

repo="$(gh repo view "${GITHUB_REPOSITORY}" --json defaultBranchRef,squashMergeAllowed,mergeCommitAllowed,deleteBranchOnMerge)"
branches="$({
	jq -r '.defaultBranchRef.name' <<<"${repo}"
	jq -r '.source.branch, (.environments[].branch // empty)' "${CONFIG}"
})"
head="$(pr_field .headRefName)"

# A fork can name its branch like an environment, so only trust our own
method='squash'
if [ "$(pr_field .isCrossRepository)" = 'false' ] && grep -qxF -- "${head}" <<<"${branches}"; then
	method='merge'
	[ "$(jq -r .mergeCommitAllowed <<<"${repo}")" = 'true' ] ||
		refuse "\`${head}\` needs a merge commit, which is disabled in the repository settings."
elif [ "$(jq -r .squashMergeAllowed <<<"${repo}")" != 'true' ]; then
	method='merge'
	[ "$(jq -r .mergeCommitAllowed <<<"${repo}")" = 'true' ] ||
		refuse 'both squash and merge commits are disabled in the repository settings.'
fi

# `sha` makes GitHub refuse if commits were pushed since the checks above
if ! error="$(GH_TOKEN="${MERGE_TOKEN:-${GH_TOKEN}}" gh api --method PUT \
	"repos/${GITHUB_REPOSITORY}/pulls/${PR_NUMBER}/merge" \
	-f merge_method="${method}" -f sha="$(pr_field .headRefOid)" 2>&1 >/dev/null)"; then
	refuse "${error}"
fi

result="Merged \`${head}\` with method \`${method}\`."

# GitHub may delete the merged branch, and an app bypassing the deletion rule
# lets it happen. Environment branches must stay, so restore them.
if [ "$(pr_field .isCrossRepository)" = 'false' ] && grep -qxF -- "${head}" <<<"${branches}" &&
	[ "$(jq -r .deleteBranchOnMerge <<<"${repo}")" = 'true' ]; then
	for _ in 1 2 3 4; do
		sleep "${RETRY_DELAY}" # The deletion is not immediate
		if ! gh api "repos/${GITHUB_REPOSITORY}/git/ref/heads/${head}" >/dev/null 2>&1; then
			# With the workflow token, so that restoring does not deploy again
			if gh api --method POST "repos/${GITHUB_REPOSITORY}/git/refs" \
				-f ref="refs/heads/${head}" -f sha="$(pr_field .headRefOid)" >/dev/null; then
				result="${result} Restored \`${head}\`, deleted after the merge: the app should not bypass the deletion rule."
			else
				refuse "merged, but \`${head}\` was deleted and could not be restored at $(pr_field .headRefOid)."
			fi
			break
		fi
	done
fi

echo "${result}"
