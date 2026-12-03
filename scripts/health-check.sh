#!/usr/bin/env bash
#
# health-check.sh BASE_URL
#
# Checks a public production origin: "/" and "/api/health" must answer 200,
# and "/" must send X-Content-Type-Options: nosniff, X-Frame-Options (DENY or
# SAMEORIGIN), Strict-Transport-Security with a positive max-age, and a
# Referrer-Policy. Prints only status codes and header names:
#   route / 200
#   route /api/health 200
#   headers: ok            (or "headers: FAIL name,name")
#   health: ok             (or "health: FAIL", exit 1)
# BASE_URL must pass check-url.sh, else only its failure line is printed.

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)

if ! OUT=$(bash "$SCRIPT_DIR/check-url.sh" "$@"); then
  printf '%s\n' "$OUT"
  exit 1
fi
BASE=$1
FAILED=0

for path in / /api/health; do
  CODE=$(curl --silent --proto '=https' --output /dev/null --write-out '%{http_code}' \
    --max-time 20 "$BASE$path" 2>/dev/null || true)
  [[ "$CODE" =~ ^[0-9]{3}$ ]] || CODE=000
  printf 'route %s %s\n' "$path" "$CODE"
  [ "$CODE" = "200" ] || FAILED=1
done

HEADERS=$(mktemp)
trap 'rm -f "$HEADERS"' EXIT
curl --silent --proto '=https' --output /dev/null --dump-header "$HEADERS" --max-time 20 \
  "$BASE/" >/dev/null 2>&1 || true

# header NAME: the last value sent for NAME (case-insensitive), trimmed.
header() {
  tr -d '\r' <"$HEADERS" | awk -v want="$1" '
    { i = index($0, ":"); if (i == 0) next
      name = tolower(substr($0, 1, i - 1))
      if (name == want) { v = substr($0, i + 1); gsub(/^[ \t]+|[ \t]+$/, "", v); last = v } }
    END { print last }'
}

MISSING=()
[ "$(header x-content-type-options | tr '[:upper:]' '[:lower:]')" = "nosniff" ] || MISSING+=(x-content-type-options)
[[ "$(header x-frame-options | tr '[:lower:]' '[:upper:]')" =~ ^(DENY|SAMEORIGIN)$ ]] || MISSING+=(x-frame-options)
[[ "$(header strict-transport-security | tr '[:upper:]' '[:lower:]')" =~ (^|;)[[:space:]]*max-age=0*[1-9][0-9]*([[:space:]]*;|$) ]] \
  || MISSING+=(strict-transport-security)
[ -n "$(header referrer-policy)" ] || MISSING+=(referrer-policy)

if [ "${#MISSING[@]}" -eq 0 ]; then
  printf 'headers: ok\n'
else
  printf 'headers: FAIL %s\n' "$(IFS=,; printf '%s' "${MISSING[*]}")"
  FAILED=1
fi

if [ "$FAILED" -eq 0 ]; then
  printf 'health: ok\n'
  exit 0
fi
printf 'health: FAIL\n'
exit 1
