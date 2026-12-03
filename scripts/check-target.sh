#!/usr/bin/env bash
#
# check-target.sh TARGET TAG
#
# Refuses a tag that may not go to TARGET, before any credential is used:
#   - TARGET must be "production" or "staging", else "verify: FAIL invalid-target";
#   - staging needs STAGING_ENABLED=true (repository variable), else
#     "verify: FAIL staging-not-configured";
#   - production takes only plain vX.Y.Z tags and staging only vX.Y.Z-rc.N
#     tags, else "verify: FAIL tag-not-for-target".
# Prints exactly "target: ok" and exits 0 on success.

fail() {
  printf 'verify: FAIL %s\n' "$1"
  exit 1
}

[ "$#" -eq 2 ] || fail invalid-target
TARGET=$1
TAG=$2

case "$TARGET" in
  production) TAG_RE='^v[0-9]+\.[0-9]+\.[0-9]+$' ;;
  staging)
    [ "${STAGING_ENABLED:-}" = "true" ] || fail staging-not-configured
    TAG_RE='^v[0-9]+\.[0-9]+\.[0-9]+-rc\.[0-9]+$'
    ;;
  *) fail invalid-target ;;
esac

[[ "$TAG" =~ $TAG_RE ]] || fail tag-not-for-target

printf 'target: ok\n'
exit 0
