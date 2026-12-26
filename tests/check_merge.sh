#!/usr/bin/env bash
# Test scripts/merge.sh with a stand-in for the `gh` command

set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "${TMP}"' EXIT

cat >"${TMP}/gh" <<'SH'
#!/bin/sh
case "$1" in
	pr) echo "${FAKE_PR}" ;;
	repo) echo "${FAKE_REPO}" ;;
	api)
		echo "$* token=${GH_TOKEN}" >>"${FAKE_CALLS}"
		case "$2" in */git/ref/heads/*) exit "${FAKE_REF_STATUS:-0}" ;; esac
		;;
esac
SH
chmod +x "${TMP}/gh"
export PATH="${TMP}:${PATH}" FAKE_CALLS="${TMP}/calls" RETRY_DELAY=0
export PR_NUMBER=1 GITHUB_REPOSITORY=owner/repo GH_TOKEN=read MERGE_TOKEN=write
export PROMOTION_CONFIG="${TMP}/promotion.json"
echo '{"source": {"branch": "dev"}, "environments": [{"branch": "main"}, {"tag": "v{version}"}]}' >"${PROMOTION_CONFIG}"

fail() {
	echo "FAIL: $*" >&2
	exit 1
}

# run <pr overrides> <repo overrides>: leaves the merge call, if any, in FAKE_CALLS
run() {
	FAKE_PR=$(jq -nc '{state: "OPEN", isDraft: false, mergeStateStatus: "CLEAN", reviewDecision: "APPROVED",
		headRefName: "feat/x", headRefOid: "abc", isCrossRepository: false}'" + ${1:-{\}}")
	FAKE_REPO=$(jq -nc '{defaultBranchRef: {name: "trunk"}, squashMergeAllowed: true, mergeCommitAllowed: true}'" + ${2:-{\}}")
	export FAKE_PR FAKE_REPO
	: >"${FAKE_CALLS}"
	bash "${ROOT}/scripts/merge.sh" >/dev/null 2>&1
}

merges_with() {
	local method="$1"
	shift
	run "$@" || fail "should merge: $*"
	grep -q "merge_method=${method} -f sha=abc token=write" "${FAKE_CALLS}" || fail "should use ${method}: $*"
}

refuses() {
	if run "$@"; then fail "should refuse: $*"; fi
	[ ! -s "${FAKE_CALLS}" ] || fail "should not call merge: $*"
}

echo 'merge methods'
merges_with squash
for head in trunk dev main; do
	merges_with merge "{headRefName: \"${head}\"}"
done
merges_with squash '{headRefName: "dev", isCrossRepository: true}'
merges_with merge '{}' '{squashMergeAllowed: false}'
refuses '{headRefName: "dev"}' '{mergeCommitAllowed: false}'
refuses '{}' '{squashMergeAllowed: false, mergeCommitAllowed: false}'

echo 'deleted branches'
restored() {
	grep -q 'git/refs -f ref=refs/heads/main -f sha=abc token=read' "${FAKE_CALLS}"
}
export FAKE_REF_STATUS=1 # The branch is gone after the merge
run '{headRefName: "main"}' '{deleteBranchOnMerge: true}' || fail 'should merge'
restored || fail 'environment branch should be restored'
run '{}' '{deleteBranchOnMerge: true}' || fail 'should merge'
if grep -q 'git/ref' "${FAKE_CALLS}"; then fail 'feature branch should stay deleted'; fi
export FAKE_REF_STATUS=0
run '{headRefName: "main"}' '{deleteBranchOnMerge: true}' || fail 'should merge'
if restored; then fail 'existing branch should not be created'; fi

echo 'refusals'
refuses '{state: "MERGED"}'
refuses '{isDraft: true}'
refuses '{reviewDecision: "REVIEW_REQUIRED"}'
refuses '{reviewDecision: "CHANGES_REQUESTED"}'
for status in BLOCKED DIRTY BEHIND UNSTABLE UNKNOWN; do
	refuses "{mergeStateStatus: \"${status}\"}"
done

echo 'OK'
