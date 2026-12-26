#!/usr/bin/env bash
# Test scripts/promote.sh against throwaway repositories

set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
PROMOTE="${ROOT}/scripts/promote.sh"
TMP=$(mktemp -d)
trap 'rm -rf "${TMP}"' EXIT

export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@localhost
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@localhost
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export PROMOTION_CONFIG="${TMP}/promotion.json"

fail() {
	echo "FAIL: $*" >&2
	exit 1
}

commit() {
	git commit --quiet --allow-empty -m "$1"
	git push --quiet origin HEAD:dev
	git fetch --quiet origin
}

# New repository with one commit on `dev`, and the given config
setup() {
	rm -rf "${TMP}/remote" "${TMP}/work"
	git init --quiet --bare "${TMP}/remote"
	git clone --quiet "${TMP}/remote" "${TMP}/work" 2>/dev/null
	cd "${TMP}/work"
	git checkout --quiet -b dev
	echo "$1" >"${PROMOTION_CONFIG}"
	commit 'first'
}

promote() {
	"${PROMOTE}" apply "$@" >/dev/null 2>&1 || fail "apply $*"
	git checkout --quiet dev
	git fetch --quiet --tags --force origin
}

refuses() {
	if "${PROMOTE}" apply "$@" >/dev/null 2>&1; then fail "should refuse: $*"; fi
}

remote_rev() {
	git -C "${TMP}/remote" rev-parse "$1^{commit}"
}

branches() {
	cat <<-JSON
		{"source": {"name": "dev", "branch": "dev"}, "method": "$1",
		 "environments": [{"name": "staging", "branch": "staging"}, {"name": "production", "branch": "main"}]}
	JSON
}

echo 'fast-forward'
setup "$(branches fast-forward)"
promote staging
promote production
[ "$(remote_rev main)" = "$(remote_rev dev)" ] || fail 'main should equal dev'
commit 'second'
second=$(git rev-parse HEAD)
commit 'third'
promote staging --commit "${second}"
[ "$(remote_rev staging)" = "${second}" ] || fail 'staging should be at the chosen commit'
promote production
[ "$(remote_rev main)" = "${second}" ] || fail 'production should follow staging, not dev'
promote production # Already up to date
refuses staging --commit "${second}~1"
refuses unknown
git checkout --quiet -b hotfix origin/staging
git commit --quiet --allow-empty -m 'hotfix'
git push --quiet origin HEAD:staging
git fetch --quiet origin
refuses staging # Diverged
refuses production --commit dev # Not on staging

echo 'merge'
setup "$(branches merge)"
promote staging
commit 'second'
promote staging
[ "$(remote_rev 'staging^2')" = "$(remote_rev dev)" ] || fail 'staging should merge dev'
before=$(remote_rev staging)
promote staging # Already up to date
[ "$(remote_rev staging)" = "${before}" ] || fail 'staging should not move'

echo 'tags'
setup '{"source": {"name": "dev", "branch": "dev"},
	"environments": [{"name": "staging", "tag": "v{version}-rc.{n}"}, {"name": "production", "tag": "v{version}"}]}'
refuses production # Nothing on staging yet
promote staging
[ "$(remote_rev v0.1.0-rc.1)" = "$(remote_rev dev)" ] || fail 'first pre-release'
commit 'second'
promote staging
[ "$(remote_rev v0.1.0-rc.2)" = "$(remote_rev dev)" ] || fail 'second pre-release'
promote staging # Already tagged
[ "$(git tag --list | wc -l)" -eq 2 ] || fail 'no extra tag expected'
promote production
[ "$(remote_rev v0.1.0)" = "$(remote_rev v0.1.0-rc.2)" ] || fail 'release'
commit 'third'
refuses staging --version 0.1.0 # Already released
promote staging
[ "$(remote_rev v0.1.1-rc.1)" = "$(remote_rev dev)" ] || fail 'next patch'
promote staging --version 1.0.0
promote production
[ "$(remote_rev v1.0.0)" = "$(remote_rev dev)" ] || fail 'chosen version'
commit 'fourth'
promote staging --version minor
[ "$(remote_rev v1.1.0-rc.1)" = "$(remote_rev dev)" ] || fail 'next minor'
refuses production --version major # Set by staging
promote production --version patch
commit 'fifth'
promote staging --version major
[ "$(remote_rev v2.0.0-rc.1)" = "$(remote_rev dev)" ] || fail 'next major'
promote production
commit 'sixth'
promote staging --version patch
[ "$(remote_rev v2.0.1-rc.1)" = "$(remote_rev dev)" ] || fail 'explicit patch'
refuses staging --version huge
promote staging --version major
commit 'seventh'
refuses staging # Lower than the open 3.0.0 pre-release
promote staging --version 3.0.0
[ "$(remote_rev v3.0.0-rc.2)" = "$(remote_rev dev)" ] || fail 'continued pre-release'

echo 'single tag environment'
setup '{"source": {"name": "dev", "branch": "dev"}, "environments": [{"name": "release", "tag": "v{version}"}]}'
promote release
promote release # Already released
[ "$(git tag --list | wc -l)" -eq 1 ] || fail 'the same commit should not be released twice'

echo 'aliases'
setup '{"source": {"name": "dev", "branch": "dev"},
	"environments": [{"name": "release", "tag": "v{version}", "aliases": ["v{major}"]}]}'
promote release --version 1.0.0
first=$(git rev-parse HEAD)
[ "$(remote_rev v1)" = "${first}" ] || fail 'alias should be created'
commit 'second'
promote release --version minor
[ "$(remote_rev v1)" = "$(remote_rev v1.1.0)" ] || fail 'alias should move'
commit 'third'
promote release --version major
[ "$(remote_rev v2)" = "$(remote_rev dev)" ] || fail 'new major alias'
[ "$(remote_rev v1)" = "$(remote_rev v1.1.0)" ] || fail 'previous major alias should stay'
commit 'fourth'
promote release --version 1.0.1 # Older line than 1.1.0
[ "$(remote_rev v1)" = "$(remote_rev v1.1.0)" ] || fail 'alias should not move back'

echo 'minor aliases'
setup '{"source": {"name": "dev", "branch": "dev"},
	"environments": [{"name": "release", "tag": "v{version}", "aliases": ["v{major}", "v{major}.{minor}"]}]}'
promote release --version 1.0.0
[ "$(remote_rev v1.0)" = "$(remote_rev dev)" ] || fail 'minor alias should be created'
commit 'second'
promote release # Patch
[ "$(remote_rev v1.0)" = "$(remote_rev v1.0.1)" ] || fail 'minor alias should move'
commit 'third'
promote release --version minor
[ "$(remote_rev v1.1)" = "$(remote_rev dev)" ] || fail 'new minor alias'
[ "$(remote_rev v1)" = "$(remote_rev v1.1.0)" ] || fail 'major alias should move'
[ "$(remote_rev v1.0)" = "$(remote_rev v1.0.1)" ] || fail 'previous minor alias should stay'

echo 'summary'
setup '{"source": {"name": "dev", "branch": "dev"},
	"environments": [{"name": "release", "tag": "v{version}", "aliases": ["v{major}", "v{major}.{minor}"]}]}'
summary=$("${PROMOTE}" plan release 2>&1 >/dev/null)
for line in "Commit \`$(git rev-parse --short HEAD)\` to \`v0.1.0\` (tag)" \
	"(first \`v{version}\` tag)" "Also moves: \`v0\`, \`v0.1\`"; do
	grep -qxF -- "${line}" <<<"${summary}" || fail "unexpected summary: ${summary}"
done
setup "$(branches fast-forward)"
promote staging
commit 'Add feature (#12)'
summary=$(GITHUB_SERVER_URL=https://github.com GITHUB_REPOSITORY=owner/repo \
	"${PROMOTE}" plan staging 2>&1 >/dev/null)
line="- \`$(git rev-parse --short HEAD)\` Add feature ([#12](https://github.com/owner/repo/pull/12))"
grep -qxF -- "${line}" <<<"${summary}" || fail "unexpected summary: ${summary}"

echo 'OK'
