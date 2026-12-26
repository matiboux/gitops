#!/usr/bin/env bash
# Test scripts/check_role.sh with a stand-in for the `gh` command

set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "${TMP}"' EXIT

printf '#!/bin/sh\necho "${FAKE_ROLE}"\n' >"${TMP}/gh"
chmod +x "${TMP}/gh"
export PATH="${TMP}:${PATH}" ACTOR=someone GITHUB_REPOSITORY=owner/repo
export PROMOTION_CONFIG="${TMP}/promotion.json"

check() {
	FAKE_ROLE="$1" bash "${ROOT}/scripts/check_role.sh" >/dev/null 2>&1
}

fail() {
	echo "FAIL: $*" >&2
	exit 1
}

echo 'roles'
if check admin; then fail 'missing config should be refused'; fi
echo '{}' >"${PROMOTION_CONFIG}"
check admin || fail 'admin is allowed by default'
check maintain || fail 'maintain is allowed by default'
if check write; then fail 'write is refused by default'; fi
echo '{"allowedRoles": ["write"]}' >"${PROMOTION_CONFIG}"
check write || fail 'write is allowed by the config'
if check admin; then fail 'admin is not listed in the config'; fi

echo 'OK'
