#!/usr/bin/env bash
#
# incident.sh fail REPORT_FILE | incident.sh ok
#
# Keeps at most one open issue labelled "incident" in GH_REPO, through gh
# (GH_TOKEN, GH_REPO in env). "fail" comments REPORT_FILE (health-check.sh
# output: status codes and header names only) and RUN_URL on the open incident,
# or opens one. "ok" closes every open incident. Prints exactly one of
# "incident: opened", "incident: updated", "incident: closed", "incident: none"
# or "incident: FAIL" (exit 1). gh output is never printed.

fail() {
  printf 'incident: FAIL\n'
  exit 1
}

MODE=${1:-}
case "$MODE" in
  fail) [ "$#" -eq 2 ] && [ -f "$2" ] || fail ;;
  ok) [ "$#" -eq 1 ] || fail ;;
  *) fail ;;
esac

gh label create incident --color B60205 --description 'Production health check failure' \
  --force >/dev/null 2>&1 || fail
OPEN=$(gh issue list --label incident --state open --limit 100 --json number \
  --jq '.[].number' 2>/dev/null) || fail
for n in $OPEN; do
  [[ "$n" =~ ^[0-9]+$ ]] || fail
done

if [ "$MODE" = "ok" ]; then
  [ -n "$OPEN" ] || { printf 'incident: none\n'; exit 0; }
  for n in $OPEN; do
    gh issue close "$n" --comment "Recovered: ${RUN_URL:-}" >/dev/null 2>&1 || fail
  done
  printf 'incident: closed\n'
  exit 0
fi

BODY=$(mktemp)
trap 'rm -f "$BODY"' EXIT
{
  printf 'Production health check failed: %s\n\n```\n' "${RUN_URL:-}"
  cat "$2"
  printf '```\n'
} >"$BODY"

FIRST=${OPEN%%$'\n'*}
if [ -n "$FIRST" ]; then
  gh issue comment "$FIRST" --body-file "$BODY" >/dev/null 2>&1 || fail
  printf 'incident: updated\n'
else
  gh issue create --title 'Production health check failing' --label incident \
    --body-file "$BODY" >/dev/null 2>&1 || fail
  printf 'incident: opened\n'
fi
exit 0
