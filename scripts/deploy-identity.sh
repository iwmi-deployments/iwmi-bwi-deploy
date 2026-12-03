#!/usr/bin/env bash
#
# deploy-identity.sh JSON_FILE TARGET
#
# JSON_FILE is the stdout (alone) of `vercel deploy --prebuilt [--prod] --format json`
# (vercel 68.4.0). The object is built by getDeploymentOutputJson in
# @vercel/cli-support dist/commands/deploy/index.js:
#   id, url ("https://" + host), productionUrl, inspectorUrl, readyState,
#   target (deployment.target ?? null), environment ("production" when target is
#   production, else "preview", or a custom environment's slug), deploymentApiUrl,
#   and when present buildMachine, warning, warnings, aliasWarning, aliasError,
#   error; the deploy command adds deploymentProtection (and verification only
#   with --verify, which the workflow does not pass).
# TARGET is the workflow target:
#   production: target "production" and environment "production";
#   staging:    target null (or "preview") and environment "preview".
# On success prints exactly two lines:
#   deployment_id=<id>
#   url=https://<host>
# Anything else (missing/empty file, not exactly one JSON object, bad id or host,
# wrong target or environment, readyState not READY, an error member, a TARGET
# other than production or staging) prints only
# "stage vercel-deploy-identity: FAIL (exit 1)" and exits 1.
#
# All checks live in the one jq program below. \A and \z anchor the whole
# string: jq's ^/$ would also match around an embedded newline.

fail() {
  printf 'stage vercel-deploy-identity: FAIL (exit 1)\n'
  exit 1
}

[ "$#" -eq 2 ] && [ -f "$1" ] || fail
case "$2" in
  production | staging) ;;
  *) fail ;;
esac

IDENTITY=$(jq -r -s --arg want "$2" '
  if length != 1 or (.[0] | type) != "object" then error("shape") else .[0] end
  | if (.id | type) == "string" and (.id | test("\\Adpl_[A-Za-z0-9]+\\z"))
      and (.url | type) == "string"
      and (.url | test("\\Ahttps://[a-z0-9-]+(\\.[a-z0-9-]+)*\\.vercel\\.app\\z"))
      and (if $want == "production"
             then .target == "production" and .environment == "production"
             else (.target == null or .target == "preview") and .environment == "preview" end)
      and .readyState == "READY"
      and (has("error") | not)
    then "deployment_id=\(.id)\nurl=\(.url)"
    else error("identity") end
' "$1" 2>/dev/null) || fail

printf '%s\n' "$IDENTITY"
