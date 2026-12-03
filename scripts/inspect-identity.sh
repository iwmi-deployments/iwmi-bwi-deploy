#!/usr/bin/env bash
#
# inspect-identity.sh JSON_FILE
#
# JSON_FILE is the stdout (alone) of `vercel inspect <host> --format json`
# (vercel 68.4.0, printJson in @vercel/cli-support dist/commands-deployments.js):
# one JSON object with "id", "name", "url" (a host, no scheme), "target"
# (customEnvironment slug ?? target ?? "preview"), "readyState", "createdAt" and,
# when set, "aliases", "builds", "routes", "contextName".
# On success prints exactly one line:
#   deployment_id=<id>
# Anything else (missing/empty file, not exactly one JSON object, bad id,
# target not production, readyState not READY) prints only
# "stage vercel-inspect-identity: FAIL (exit 1)" and exits 1.

fail() {
  printf 'stage vercel-inspect-identity: FAIL (exit 1)\n'
  exit 1
}

[ "$#" -eq 1 ] && [ -f "$1" ] || fail

IDENTITY=$(jq -r -s '
  if length != 1 or (.[0] | type) != "object" then error("shape") else .[0] end
  | if (.id | type) == "string" and (.id | test("\\Adpl_[A-Za-z0-9]+\\z"))
      and .target == "production"
      and .readyState == "READY"
    then "deployment_id=\(.id)"
    else error("identity") end
' "$1" 2>/dev/null) || fail

printf '%s\n' "$IDENTITY"
