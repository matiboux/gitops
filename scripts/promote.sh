#!/usr/bin/env bash
# Promote a commit to the next environment, as described in the config file.
#
# Usage:
#   promote.sh plan  <environment> [--commit <rev>] [--version <version>]
#   promote.sh apply <environment> [--commit <rev>] [--version <version>]
#
# `plan` changes nothing. It prints `key=value` lines on stdout (GitHub outputs
# format) and a readable summary on stderr. `apply` updates the remote.
#
# Environments are ordered in the config: each one is promoted from the previous
# one, and the first one from the source branch. An environment tracks either
# a `branch` (method `fast-forward` or `merge`) or a `tag` pattern, such as
# `v{version}` or `v{version}-rc.{n}`.
#
# A tag environment without `{n}` can list `aliases`, such as `v{major}`: tags
# moved to each release that is the latest of its major (or minor) version.
#
# For tags, <version> is `X.Y.Z`, or `patch` (default), `minor` or `major` to
# take the next one after the latest release.

set -euo pipefail

CONFIG="${PROMOTION_CONFIG:-.github/promotion.json}"
REMOTE="${PROMOTION_REMOTE:-origin}"

die() {
	echo "ERROR: $*" >&2
	exit 1
}

config() {
	jq -r "$@" "${CONFIG}"
}

branch_head() {
	git rev-parse --verify --quiet "refs/remotes/${REMOTE}/$1^{commit}"
}

is_ancestor() {
	git merge-base --is-ancestor "$1" "$2"
}

# Regex matching the tags of a pattern, capturing the version then the number
tag_regex() {
	local regex
	regex=$(printf '%s' "$1" | sed 's/[.+]/\\&/g')
	regex=${regex//'{version}'/'([0-9]+\.[0-9]+\.[0-9]+)'}
	regex=${regex//'{n}'/'([0-9]+)'}
	printf '^%s$' "${regex}"
}

# Tags of a pattern as `version n tag` lines, oldest first
list_tags() {
	local regex tag
	regex=$(tag_regex "$1")
	git tag --list | while read -r tag; do
		if [[ ${tag} =~ ${regex} ]]; then
			echo "${BASH_REMATCH[1]} ${BASH_REMATCH[2]:-0} ${tag}"
		fi
	done | sort -k1,1V -k2,2n
}

# Version following a release, for a `patch`, `minor` or `major` bump
next_version() {
	local major minor patch
	IFS=. read -r major minor patch <<<"$1"
	case "$2" in
		major) echo "$((major + 1)).0.0" ;;
		minor) echo "${major}.$((minor + 1)).0" ;;
		*) echo "${major}.${minor}.$((patch + 1))" ;;
	esac
}

# Resolve everything needed to promote to an environment
resolve() {
	local name="$1" commit="$2"

	[ -f "${CONFIG}" ] || die "Config file '${CONFIG}' not found"

	INDEX=$(config --arg name "${name}" '[.environments[].name] | index($name) // empty')
	[ -n "${INDEX}" ] || die "Unknown environment '${name}', expected one of: $(config '[.environments[].name] | join(", ")')"

	TARGET_BRANCH=$(config ".environments[${INDEX}].branch // empty")
	TARGET_TAG=$(config ".environments[${INDEX}].tag // empty")
	if [ -n "${TARGET_BRANCH}" ]; then
		METHOD=$(config ".environments[${INDEX}].method // .method // \"fast-forward\"")
		case "${METHOD}" in
			fast-forward | merge) ;;
			*) die "Unknown method '${METHOD}', expected 'fast-forward' or 'merge'" ;;
		esac
	elif [ -n "${TARGET_TAG}" ]; then
		METHOD='tag'
	else
		die "Environment '${name}' needs a 'branch' or a 'tag' in ${CONFIG}"
	fi

	# Source: the previous environment, or the source branch
	local previous='.source'
	[ "${INDEX}" -eq 0 ] || previous=".environments[$((INDEX - 1))]"
	SOURCE_NAME=$(config "${previous}.name")
	SOURCE_BRANCH=$(config "${previous}.branch // empty")
	SOURCE_VERSION=''

	local head
	if [ -n "${SOURCE_BRANCH}" ]; then
		head=$(branch_head "${SOURCE_BRANCH}") || die "Branch '${SOURCE_BRANCH}' not found on ${REMOTE}"
	else
		local pattern latest
		pattern=$(config "${previous}.tag")
		latest=$(list_tags "${pattern}" | tail -n 1)
		[ -n "${latest}" ] || die "Nothing to promote: no '${pattern}' tag for ${SOURCE_NAME} yet"
		SOURCE_VERSION=${latest%% *}
		head=$(git rev-parse "${latest##* }^{commit}")
	fi

	SHA="${head}"
	if [ -n "${commit}" ]; then
		SHA=$(git rev-parse --verify --quiet "${commit}^{commit}") || die "Commit '${commit}' not found"
		is_ancestor "${SHA}" "${head}" || die "Commit '${commit}' is not on ${SOURCE_NAME}"
	fi
}

# Commits of a range as a Markdown list, with pull request numbers linked when
# the repository is known (GitHub Actions)
list_changes() {
	local url=''
	[ -z "${GITHUB_REPOSITORY:-}" ] ||
		url="${GITHUB_SERVER_URL:-https://github.com}/${GITHUB_REPOSITORY}"
	git log --no-merges --format='- `%h` %s' "$1" |
		if [ -n "${url}" ]; then
			sed -E "s|\(#([0-9]+)\)|([#\1](${url}/pull/\1))|g"
		else
			cat
		fi
}

# Sets CHANGES (commit list) and UP_TO_DATE for a branch target
check_branch() {
	local head
	UP_TO_DATE='false'

	if ! head=$(branch_head "${TARGET_BRANCH}"); then
		CHANGES="(new branch \`${TARGET_BRANCH}\`)"
		return
	fi

	if [ "${METHOD}" = 'merge' ]; then
		if is_ancestor "${SHA}" "${head}"; then UP_TO_DATE='true'; fi
	elif [ "${SHA}" = "${head}" ]; then
		UP_TO_DATE='true'
	elif is_ancestor "${SHA}" "${head}"; then
		die "'${TARGET_BRANCH}' is already ahead of this commit, fast-forward only moves forward"
	elif ! is_ancestor "${head}" "${SHA}"; then
		die "'${TARGET_BRANCH}' has commits that ${SOURCE_NAME} does not have. Merge '${TARGET_BRANCH}' back into the source branch first (see the hotfix instructions)"
	fi

	CHANGES=$(list_changes "${head}..${SHA}")
}

# Sets VERSION, TAG, CHANGES and UP_TO_DATE for a tag target
check_tag() {
	local requested="$1" final latest existing last_n
	UP_TO_DATE='false'

	# Without a requested version, a commit already tagged here is not tagged again
	if [ -z "${requested}${SOURCE_VERSION}" ]; then
		local version tagged
		while read -r version _ tagged; do
			if [ -n "${tagged}" ] && [ "$(git rev-parse "${tagged}^{commit}")" = "${SHA}" ]; then
				VERSION="${version}"
				TAG="${tagged}"
				UP_TO_DATE='true'
				CHANGES=''
			fi
		done <<<"$(list_tags "${TARGET_TAG}")"
		[ "${UP_TO_DATE}" = 'false' ] || return 0
	fi

	final=$(config "[.environments[] | select(.tag != null) | .tag | select(contains(\"{n}\") | not)] | last // \"v{version}\"")

	if [ -n "${SOURCE_VERSION}" ]; then
		[ -z "${requested}" ] || [ "${requested}" = "${SOURCE_VERSION}" ] ||
			die "Version is ${SOURCE_VERSION}, set by ${SOURCE_NAME}"
		VERSION="${SOURCE_VERSION}"
	elif [[ ${requested} =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
		VERSION="${requested}"
	else
		[[ ${requested} =~ ^(|minor|major)$ ]] ||
			die "Version '${requested}' is not X.Y.Z, patch, minor or major"
		latest=$(list_tags "${final}" | tail -n 1)
		if [ -n "${latest}" ]; then
			VERSION=$(next_version "${latest%% *}" "${requested}")
		elif [ "${requested}" = 'major' ]; then
			VERSION='1.0.0'
		else
			VERSION='0.1.0'
		fi
	fi

	# A released version is closed to further pre-releases
	if [[ ${TARGET_TAG} == *'{n}'* ]] &&
		git rev-parse --verify --quiet "refs/tags/${final//'{version}'/${VERSION}}" >/dev/null; then
		die "Version ${VERSION} is already released"
	fi

	# The next environment takes the highest pre-release, so never go below it
	if [[ ${TARGET_TAG} == *'{n}'* ]]; then
		latest=$(list_tags "${TARGET_TAG}" | tail -n 1)
		latest=${latest%% *}
		if [ -n "${latest}" ] && [ "${latest}" != "${VERSION}" ] &&
			[ "$(printf '%s\n' "${latest}" "${VERSION}" | sort -V | tail -n 1)" = "${latest}" ]; then
			die "Version ${VERSION} is lower than the pre-release ${latest}, set the version to ${latest} to continue it"
		fi
	fi

	existing=$(list_tags "${TARGET_TAG}" | awk -v v="${VERSION}" '$1 == v')
	last_n=$(echo "${existing}" | tail -n 1 | awk '{print $2}')
	TAG=${TARGET_TAG//'{version}'/${VERSION}}
	TAG=${TAG//'{n}'/$((${last_n:-0} + 1))}

	# Already tagged on this commit
	local _ tag
	while read -r _ _ tag; do
		if [ -n "${tag}" ] && [ "$(git rev-parse "${tag}^{commit}")" = "${SHA}" ]; then
			TAG="${tag}"
			UP_TO_DATE='true'
		fi
	done <<<"${existing}"

	if [ "${UP_TO_DATE}" = 'false' ] && git rev-parse --verify --quiet "refs/tags/${TAG}" >/dev/null; then
		die "Tag '${TAG}' already exists on another commit"
	fi

	latest=$(list_tags "${TARGET_TAG}" | tail -n 1)
	if [ -n "${latest}" ]; then
		CHANGES=$(list_changes "${latest##* }..${SHA}")
	else
		CHANGES="(first \`${TARGET_TAG}\` tag)"
	fi
}

apply_branch() {
	if [ "${METHOD}" = 'merge' ] && branch_head "${TARGET_BRANCH}" >/dev/null; then
		git checkout --quiet --detach "refs/remotes/${REMOTE}/${TARGET_BRANCH}"
		git merge --quiet --no-ff -m "Promote ${SOURCE_NAME} to ${ENVIRONMENT}" "${SHA}"
		git push "${REMOTE}" "HEAD:refs/heads/${TARGET_BRANCH}"
	else
		# Never forced: the push is rejected if the branch moved in the meantime
		git push "${REMOTE}" "${SHA}:refs/heads/${TARGET_BRANCH}"
	fi
}

# Aliases to move to VERSION, one per line
list_aliases() {
	local pattern alias major minor latest
	[[ ${TARGET_TAG} != *'{n}'* ]] || return 0
	IFS=. read -r major minor _ <<<"${VERSION}"

	config ".environments[${INDEX}].aliases // [] | .[]" | while read -r pattern; do
		alias=${pattern//'{major}'/${major}}
		alias=${alias//'{minor}'/${minor}}
		# Highest release sharing this alias, counting the new one
		latest=$({
			list_tags "${TARGET_TAG}" | awk '{print $1}'
			echo "${VERSION}"
		} | awk -F . -v major="${major}" -v minor="${minor}" -v pattern="${pattern}" \
			'$1 == major && (index(pattern, "{minor}") == 0 || $2 == minor)' | sort -V | tail -n 1)
		[ "${latest}" != "${VERSION}" ] || echo "${alias}"
	done
}

apply_tag() {
	local alias message="Promote ${SOURCE_NAME} to ${ENVIRONMENT}"
	local refs=("refs/tags/${TAG}")

	git tag --annotate --message "${message}" "${TAG}" "${SHA}"
	for alias in ${ALIASES}; do
		git tag --force --annotate --message "${message} (${TAG})" "${alias}" "${SHA}"
		refs+=("+refs/tags/${alias}") # Aliases move, so they are forced
	done
	git push --atomic "${REMOTE}" "${refs[@]}"
}

main() {
	local command="${1:-}" commit='' version=''
	ENVIRONMENT="${2:-}"
	[[ ${command} == 'plan' || ${command} == 'apply' ]] && [ -n "${ENVIRONMENT}" ] ||
		die "Usage: promote.sh plan|apply <environment> [--commit <rev>] [--version <version>]"
	shift 2
	while [ $# -gt 0 ]; do
		case "$1" in
			--commit) commit="${2:-}" ;;
			--version) version="${2:-}" ;;
			*) die "Unknown option '$1'" ;;
		esac
		shift 2
	done

	[ "${version}" != 'patch' ] || version='' # Same as the default

	resolve "${ENVIRONMENT}" "${commit}"
	VERSION=''
	TAG=''
	ALIASES=''
	if [ "${METHOD}" = 'tag' ]; then
		check_tag "${version}"
		ALIASES=$(list_aliases)
	else
		[ -z "${version}" ] || die "A version only applies to tag environments"
		check_branch
	fi

	local target="${TARGET_BRANCH:-${TAG}}"
	{
		echo "## Promote ${SOURCE_NAME} to ${ENVIRONMENT}"
		echo
		echo "Commit \`$(git rev-parse --short "${SHA}")\` to \`${target}\` (${METHOD})"
		echo
		if [ "${UP_TO_DATE}" = 'true' ]; then
			echo 'Nothing to promote, already up to date.'
		else
			echo "${CHANGES:-(no commits to list)}"
			# Each alias as code, separated by commas
			[ -z "${ALIASES}" ] || printf '\nAlso moves: %s\n' "$(sed 's/.*/`&`/' <<<"${ALIASES}" | paste -sd , | sed 's/,/, /g')"
		fi
	} >&2

	if [ "${command}" = 'plan' ]; then
		echo "sha=${SHA}"
		echo "method=${METHOD}"
		echo "version=${VERSION}"
		echo "tag=${TAG}"
		echo "up_to_date=${UP_TO_DATE}"
	elif [ "${UP_TO_DATE}" = 'false' ]; then
		if [ "${METHOD}" = 'tag' ]; then apply_tag; else apply_branch; fi
	fi
}

main "$@"
