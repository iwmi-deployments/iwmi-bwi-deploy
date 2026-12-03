#!/usr/bin/env bash
#
# Self-contained test suite for scripts/verify-release.sh, scripts/fetch-source.sh,
# scripts/check-run.sh, scripts/quiet.sh, scripts/tool-digest.sh, scripts/deploy-identity.sh,
# the Deploy/Verify public routes/Record promotion step bodies and the tools lockfile. Builds fixture repositories under mktemp -d, runs every
# required case, prints PASS/FAIL per case, and exits non-zero if any case fails.

set -u

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)
VERIFY="$ROOT/scripts/verify-release.sh"
CHECK_RUN="$ROOT/scripts/check-run.sh"
FETCH="$ROOT/scripts/fetch-source.sh"
QUIET="$ROOT/scripts/quiet.sh"
ALLOWLIST_REAL="$ROOT/releases/production.json"

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

PASS_COUNT=0
FAIL_COUNT=0

ok() {
  printf 'PASS %s\n' "$1"
  PASS_COUNT=$((PASS_COUNT + 1))
}

bad() {
  printf 'FAIL %s: %s\n' "$1" "$2"
  FAIL_COUNT=$((FAIL_COUNT + 1))
}

git_fx() {
  repo=$1
  shift
  git -C "$repo" -c user.name="Fixture" -c user.email=fixture "$@"
}

make_allowlist() {
  out=$1
  tag=$2
  tagobj=$3
  commit=$4
  tree=$5
  jq -n --arg tag "$tag" --arg tagobj "$tagobj" --arg commit "$commit" --arg tree "$tree" \
    '{source_repository: "acme/example", releases: {($tag): {tag_object: $tagobj, commit: $commit, tree: $tree}}}' \
    >"$out"
}

# Fixture fetches go through fetch-source.sh's allowlist gate with an entry
# that only has to exist and be well-formed; verify-release.sh then checks the
# case's own allowlist.
fetch_src() {
  tag=$1
  url=$2
  dest=$(mktemp -d "$WORK/src.XXXXXX")
  gate="$dest.allow.json"
  z=0000000000000000000000000000000000000000
  make_allowlist "$gate" "$tag" "$z" "$z" "$z"
  out=$(FETCH_URL_OVERRIDE="$url" "$FETCH" "$gate" "$tag" "$dest" 2>&1)
  status=$?
  if [ "$status" -ne 0 ]; then
    printf 'SETUP FAILURE: fetch %s from %s failed: %s\n' "$tag" "$url" "$out" >&2
    exit 1
  fi
  printf '%s' "$dest"
}

run_verify() {
  VERIFY_STDOUT=$("$VERIFY" "$@" 2>"$WORK/stderr.tmp")
  VERIFY_EXIT=$?
  VERIFY_STDERR=$(cat "$WORK/stderr.tmp")
}

check_case() {
  name=$1
  expected_out=$2
  expected_exit=$3
  if [ "$VERIFY_STDOUT" = "$expected_out" ] && [ "$VERIFY_EXIT" -eq "$expected_exit" ] && [ -z "$VERIFY_STDERR" ]; then
    ok "$name"
  else
    bad "$name" "stdout=[$VERIFY_STDOUT] exit=$VERIFY_EXIT stderr=[$VERIFY_STDERR] expected_out=[$expected_out] expected_exit=$expected_exit"
  fi
}

## --- Build the fixture upstream repository ---------------------------------

UPSTREAM="$WORK/upstream"
git -c init.defaultBranch=main init --quiet "$UPSTREAM"

printf 'one\n' >"$UPSTREAM/file.txt"
git_fx "$UPSTREAM" add file.txt
git_fx "$UPSTREAM" commit --quiet -m "commit 1"

printf 'two\n' >"$UPSTREAM/file.txt"
git_fx "$UPSTREAM" add file.txt
git_fx "$UPSTREAM" commit --quiet -m "commit 2"

git_fx "$UPSTREAM" tag -a v9.9.9-rc.1 -m "release 9.9.9-rc.1"
git_fx "$UPSTREAM" tag v9.9.8

git_fx "$UPSTREAM" checkout --quiet -b side
printf 'side\n' >"$UPSTREAM/side.txt"
git_fx "$UPSTREAM" add side.txt
git_fx "$UPSTREAM" commit --quiet -m "side commit"
git_fx "$UPSTREAM" tag -a v9.9.7 -m "release 9.9.7 (side)"
git_fx "$UPSTREAM" checkout --quiet main

git_fx "$UPSTREAM" tag -a v9.9.6-inner -m "inner tag"
INNER_TAG_OBJ=$(git -C "$UPSTREAM" rev-parse refs/tags/v9.9.6-inner)
git_fx "$UPSTREAM" -c advice.nestedTag=false tag -a v9.9.6 "$INNER_TAG_OBJ" -m "outer tag pointing at a tag"

V999_TAG_OBJ=$(git -C "$UPSTREAM" rev-parse refs/tags/v9.9.9-rc.1)
V999_COMMIT=$(git -C "$UPSTREAM" rev-parse "refs/tags/v9.9.9-rc.1^{commit}")
V999_TREE=$(git -C "$UPSTREAM" rev-parse "refs/tags/v9.9.9-rc.1^{tree}")

V998_OBJ=$(git -C "$UPSTREAM" rev-parse refs/tags/v9.9.8)

V997_TAG_OBJ=$(git -C "$UPSTREAM" rev-parse refs/tags/v9.9.7)
V997_COMMIT=$(git -C "$UPSTREAM" rev-parse "refs/tags/v9.9.7^{commit}")
V997_TREE=$(git -C "$UPSTREAM" rev-parse "refs/tags/v9.9.7^{tree}")

V996_TAG_OBJ=$(git -C "$UPSTREAM" rev-parse refs/tags/v9.9.6)

export CONTROLLER_TEST_MODE=1
export SOURCE_REPOSITORY="acme/example"
RUNNER_TEMP_DIR="$WORK/runner-temp"
mkdir -p "$RUNNER_TEMP_DIR"
export RUNNER_TEMP="$RUNNER_TEMP_DIR"

## --- Case 1: correct entry --------------------------------------------------

A1="$WORK/allow1.json"
make_allowlist "$A1" "v9.9.9-rc.1" "$V999_TAG_OBJ" "$V999_COMMIT" "$V999_TREE"
S1=$(fetch_src "v9.9.9-rc.1" "$UPSTREAM") || exit 1
run_verify "$A1" "v9.9.9-rc.1" "$S1"
check_case "case1-correct-entry" "verify: ok" 0

HEAD_SHA=$(git -C "$S1" rev-parse HEAD)
if git -C "$S1" symbolic-ref -q HEAD >/dev/null 2>&1; then
  DETACHED=no
else
  DETACHED=yes
fi
if [ "$DETACHED" = "yes" ] && [ "$HEAD_SHA" = "$V999_COMMIT" ]; then
  ok "case1-head-detached"
else
  bad "case1-head-detached" "detached=$DETACHED head=$HEAD_SHA expected=$V999_COMMIT"
fi

## --- Case 2: tag absent from allowlist --------------------------------------

A2="$WORK/allow2.json"
make_allowlist "$A2" "v9.9.8" "$V998_OBJ" "$V998_OBJ" "$V998_OBJ"
S2=$(fetch_src "v9.9.9-rc.1" "$UPSTREAM") || exit 1
run_verify "$A2" "v9.9.9-rc.1" "$S2"
check_case "case2-not-allowlisted" "verify: FAIL not-allowlisted" 1

## --- Cases 3-5: invalid tag shapes -------------------------------------------

S3=$(fetch_src "v9.9.9-rc.1" "$UPSTREAM") || exit 1

run_verify "$A1" "main" "$S3"
check_case "case3-invalid-tag-main" "verify: FAIL invalid-tag" 1

run_verify "$A1" "$V999_COMMIT" "$S3"
check_case "case4-invalid-tag-sha" "verify: FAIL invalid-tag" 1

run_verify "$A1" "v1.2.0-rc.1;id" "$S3"
check_case "case5-invalid-tag-injection" "verify: FAIL invalid-tag" 1

## --- Case 6: lightweight tag -------------------------------------------------

A6="$WORK/allow6.json"
make_allowlist "$A6" "v9.9.8" "$V998_OBJ" "$V998_OBJ" "$V998_OBJ"
S6=$(fetch_src "v9.9.8" "$UPSTREAM") || exit 1
run_verify "$A6" "v9.9.8" "$S6"
check_case "case6-not-annotated" "verify: FAIL not-annotated" 1

## --- Case 7: tag object altered in allowlist ---------------------------------

A7="$WORK/allow7.json"
BAD_OBJ="0000000000000000000000000000000000000000"
make_allowlist "$A7" "v9.9.9-rc.1" "$BAD_OBJ" "$V999_COMMIT" "$V999_TREE"
S7=$(fetch_src "v9.9.9-rc.1" "$UPSTREAM") || exit 1
run_verify "$A7" "v9.9.9-rc.1" "$S7"
check_case "case7-tag-object-mismatch" "verify: FAIL tag-object-mismatch" 1

## --- Case 8: tag re-created after allowlisting -------------------------------

UPSTREAM8="$WORK/upstream8"
cp -R "$UPSTREAM" "$UPSTREAM8"
git_fx "$UPSTREAM8" tag -d v9.9.9-rc.1 >/dev/null
git_fx "$UPSTREAM8" tag -a v9.9.9-rc.1 -m "recreated release 9.9.9-rc.1" main >/dev/null

A8="$WORK/allow8.json"
make_allowlist "$A8" "v9.9.9-rc.1" "$V999_TAG_OBJ" "$V999_COMMIT" "$V999_TREE"
S8=$(fetch_src "v9.9.9-rc.1" "$UPSTREAM8") || exit 1
run_verify "$A8" "v9.9.9-rc.1" "$S8"
check_case "case8-tag-recreated-mismatch" "verify: FAIL tag-object-mismatch" 1

## --- Case 9: correct tag object, wrong commit --------------------------------

A9="$WORK/allow9.json"
WRONG_COMMIT="1111111111111111111111111111111111111111"
make_allowlist "$A9" "v9.9.9-rc.1" "$V999_TAG_OBJ" "$WRONG_COMMIT" "$V999_TREE"
S9=$(fetch_src "v9.9.9-rc.1" "$UPSTREAM") || exit 1
run_verify "$A9" "v9.9.9-rc.1" "$S9"
check_case "case9-commit-mismatch" "verify: FAIL commit-mismatch" 1

## --- Case 10: correct tag object and commit, wrong tree ----------------------

A10="$WORK/allow10.json"
WRONG_TREE="2222222222222222222222222222222222222222"
make_allowlist "$A10" "v9.9.9-rc.1" "$V999_TAG_OBJ" "$V999_COMMIT" "$WRONG_TREE"
S10=$(fetch_src "v9.9.9-rc.1" "$UPSTREAM") || exit 1
run_verify "$A10" "v9.9.9-rc.1" "$S10"
check_case "case10-tree-mismatch" "verify: FAIL tree-mismatch" 1

## --- Case 11: tag not on main -------------------------------------------------

A11="$WORK/allow11.json"
make_allowlist "$A11" "v9.9.7" "$V997_TAG_OBJ" "$V997_COMMIT" "$V997_TREE"
S11=$(fetch_src "v9.9.7" "$UPSTREAM") || exit 1
run_verify "$A11" "v9.9.7" "$S11"
check_case "case11-not-on-main" "verify: FAIL not-on-main" 1

## --- Case 12: tag of a tag -----------------------------------------------------

A12="$WORK/allow12.json"
make_allowlist "$A12" "v9.9.6" "$V996_TAG_OBJ" "$V999_COMMIT" "$V999_TREE"
S12=$(fetch_src "v9.9.6" "$UPSTREAM") || exit 1
run_verify "$A12" "v9.9.6" "$S12"
check_case "case12-tag-target-not-commit" "verify: FAIL tag-target-not-commit" 1

## --- Case 13: allowlist with non-hex commit ------------------------------------

A13="$WORK/allow13.json"
jq -n --arg tag "v9.9.9-rc.1" --arg tagobj "$V999_TAG_OBJ" --arg tree "$V999_TREE" \
  '{source_repository: "acme/example", releases: {($tag): {tag_object: $tagobj, commit: "not-a-sha", tree: $tree}}}' \
  >"$A13"
S13=$(fetch_src "v9.9.9-rc.1" "$UPSTREAM") || exit 1
run_verify "$A13" "v9.9.9-rc.1" "$S13"
check_case "case13-allowlist-invalid-nonhex" "verify: FAIL allowlist-invalid" 1

## --- Case 14: allowlist file not JSON -------------------------------------------

A14="$WORK/allow14.json"
printf 'not json at all {' >"$A14"
S14=$(fetch_src "v9.9.9-rc.1" "$UPSTREAM") || exit 1
run_verify "$A14" "v9.9.9-rc.1" "$S14"
check_case "case14-allowlist-invalid-notjson" "verify: FAIL allowlist-invalid" 1

## --- Case 14b: allowlist file empty -----------------------------------------------

A14B="$WORK/allow14b.json"
printf '' >"$A14B"
S14B=$(fetch_src "v9.9.9-rc.1" "$UPSTREAM") || exit 1
run_verify "$A14B" "v9.9.9-rc.1" "$S14B"
check_case "case14b-allowlist-invalid-empty" "verify: FAIL allowlist-invalid" 1

## --- Case 14c: .releases is not an object -----------------------------------------

A14C="$WORK/allow14c.json"
jq -n '{source_repository: "acme/example", releases: "nope"}' >"$A14C"
S14C=$(fetch_src "v9.9.9-rc.1" "$UPSTREAM") || exit 1
run_verify "$A14C" "v9.9.9-rc.1" "$S14C"
check_case "case14c-allowlist-invalid-releases-not-object" "verify: FAIL allowlist-invalid" 1

## --- Case 15: quiet.sh success ---------------------------------------------------

MARKER15="marker-quiet-success-$$"
Q_OUT=$("$QUIET" demo sh -c "printf '%s' \"$MARKER15\"" 2>"$WORK/q15err.tmp")
Q_EXIT=$?
Q_ERR=$(cat "$WORK/q15err.tmp")
LOG15="$RUNNER_TEMP/controller-logs/demo.log"
if [ "$Q_OUT" = "stage demo: ok" ] && [ "$Q_EXIT" -eq 0 ] && [ -z "$Q_ERR" ] \
  && ! printf '%s%s' "$Q_OUT" "$Q_ERR" | grep -q "$MARKER15" \
  && [ -f "$LOG15" ] && grep -q "$MARKER15" "$LOG15"; then
  ok "case15-quiet-success"
else
  bad "case15-quiet-success" "out=[$Q_OUT] exit=$Q_EXIT err=[$Q_ERR]"
fi

## --- Case 16: quiet.sh failure ----------------------------------------------------

MARKER16="marker-quiet-fail-$$"
Q_OUT=$("$QUIET" demo sh -c "printf '%s' \"$MARKER16\"; exit 7" 2>"$WORK/q16err.tmp")
Q_EXIT=$?
Q_ERR=$(cat "$WORK/q16err.tmp")
LOG16="$RUNNER_TEMP/controller-logs/demo.log"
if [ "$Q_OUT" = "stage demo: FAIL (exit 7)" ] && [ "$Q_EXIT" -eq 7 ] && [ -z "$Q_ERR" ] \
  && ! printf '%s%s' "$Q_OUT" "$Q_ERR" | grep -q "$MARKER16" \
  && [ -f "$LOG16" ] && grep -q "$MARKER16" "$LOG16"; then
  ok "case16-quiet-failure"
else
  bad "case16-quiet-failure" "out=[$Q_OUT] exit=$Q_EXIT err=[$Q_ERR]"
fi

## --- Case 17: quiet.sh bad stage name ----------------------------------------------

Q_OUT=$("$QUIET" "Bad Name" true 2>"$WORK/q17err.tmp")
Q_EXIT=$?
Q_ERR=$(cat "$WORK/q17err.tmp")
if [ "$Q_OUT" = "stage invalid: FAIL (exit 2)" ] && [ "$Q_EXIT" -eq 2 ] && [ -z "$Q_ERR" ]; then
  ok "case17-quiet-bad-stage"
else
  bad "case17-quiet-bad-stage" "out=[$Q_OUT] exit=$Q_EXIT err=[$Q_ERR]"
fi

## --- Case 18: fetch-source leaves no remote and no key file ------------------------

RUNNER_TEMP18="$WORK/runner-temp-18"
mkdir -p "$RUNNER_TEMP18"
DEST18="$WORK/dest18"
F18_OUT=$(CONTROLLER_TEST_MODE=1 FETCH_URL_OVERRIDE="$UPSTREAM" SOURCE_REPOSITORY="acme/example" \
  SOURCE_DEPLOY_KEY="dummy-test-key-$$" RUNNER_TEMP="$RUNNER_TEMP18" \
  "$FETCH" "$A1" "v9.9.9-rc.1" "$DEST18" 2>"$WORK/f18err.tmp")
F18_EXIT=$?
REMOTE_CFG=$(git -C "$DEST18" config --get-regexp '^remote\.' 2>/dev/null)
LEFTOVER_KEYS=$(find "$RUNNER_TEMP18" -type f 2>/dev/null)
if [ "$F18_EXIT" -eq 0 ] && [ "$F18_OUT" = "fetch: ok" ] && [ -z "$REMOTE_CFG" ] && [ -z "$LEFTOVER_KEYS" ]; then
  ok "case18-fetch-no-remote-no-key"
else
  bad "case18-fetch-no-remote-no-key" "exit=$F18_EXIT out=[$F18_OUT] remote=[$REMOTE_CFG] leftover=[$LEFTOVER_KEYS]"
fi

## --- Case 20: lookup-only mode ----------------------------------------------------

run_verify "$A1" "v9.9.9-rc.1"
check_case "case20-lookup-ok" "allowlist: ok" 0
run_verify "$A1" "v9.9.8"
check_case "case20-lookup-not-allowlisted" "verify: FAIL not-allowlisted" 1

## --- Case 21: fetch refuses before any key or fetch --------------------------------
# v9.9.8 is a real tag upstream but absent from A1; main and a raw SHA are not tags.

for req in v9.9.8 main "$V999_COMMIT"; do
  case "$req" in
    v9.9.8) want="verify: FAIL not-allowlisted" ;;
    *) want="verify: FAIL invalid-tag" ;;
  esac
  RT21=$(mktemp -d "$WORK/rt21.XXXXXX")
  DEST21="$RT21/dest"
  F21_OUT=$(CONTROLLER_TEST_MODE=1 FETCH_URL_OVERRIDE="$UPSTREAM" SOURCE_REPOSITORY="acme/example" \
    SOURCE_DEPLOY_KEY="dummy-test-key-$$" RUNNER_TEMP="$RT21" \
    "$FETCH" "$A1" "$req" "$DEST21" 2>"$WORK/f21err.tmp")
  F21_EXIT=$?
  F21_ERR=$(cat "$WORK/f21err.tmp")
  LEFTOVER21=$(find "$RT21" -mindepth 1 2>/dev/null)
  if [ "$F21_EXIT" -eq 1 ] && [ "$F21_OUT" = "$want" ] && [ -z "$F21_ERR" ] && [ -z "$LEFTOVER21" ]; then
    ok "case21-fetch-refused-$req"
  else
    bad "case21-fetch-refused-$req" "exit=$F21_EXIT out=[$F21_OUT] err=[$F21_ERR] leftover=[$LEFTOVER21]"
  fi
done

## --- Case 22: check-run.sh (actor and stale-run guard) --------------------------
# CTRL stands in for this controller repository; its main moved from OLD to NEW.

CTRL="$WORK/controller"
git -c init.defaultBranch=main init --quiet "$CTRL"
git_fx "$CTRL" commit --quiet --allow-empty -m "controller 1"
CTRL_OLD=$(git -C "$CTRL" rev-parse HEAD)
git_fx "$CTRL" commit --quiet --allow-empty -m "controller 2"
CTRL_NEW=$(git -C "$CTRL" rev-parse HEAD)

# check_run NAME EXPECTED PROMOTER ACTOR TRIGGERING_ACTOR ATTEMPT SHA
check_run() {
  CR_OUT=$(MAIN_URL_OVERRIDE="$CTRL" GITHUB_REPOSITORY="acme/controller" \
    RELEASE_PROMOTER="$3" GITHUB_ACTOR="$4" GITHUB_TRIGGERING_ACTOR="$5" \
    GITHUB_RUN_ATTEMPT="$6" GITHUB_SHA="$7" "$CHECK_RUN" 2>"$WORK/crerr.tmp")
  CR_EXIT=$?
  CR_ERR=$(cat "$WORK/crerr.tmp")
  if [ "$2" = "run: ok" ]; then want_exit=0; else want_exit=1; fi
  if [ "$CR_OUT" = "$2" ] && [ "$CR_EXIT" -eq "$want_exit" ] && [ -z "$CR_ERR" ]; then
    ok "$1"
  else
    bad "$1" "out=[$CR_OUT] exit=$CR_EXIT err=[$CR_ERR] expected=[$2]"
  fi
}

check_run case22-run-ok "run: ok" alice alice alice 1 "$CTRL_NEW"
check_run case22-wrong-actor "verify: FAIL actor-not-promoter" alice mallory alice 1 "$CTRL_NEW"
check_run case22-wrong-triggering-actor "verify: FAIL actor-not-promoter" alice alice mallory 1 "$CTRL_NEW"
check_run case22-empty-promoter "verify: FAIL actor-not-promoter" "" "" "" 1 "$CTRL_NEW"
check_run case22-attempt-2 "verify: FAIL stale-run" alice alice alice 2 "$CTRL_NEW"
check_run case22-main-moved "verify: FAIL stale-run" alice alice alice 1 "$CTRL_OLD"

## --- Case 23: tools lockfile (vercel pin, patched tar, registry + integrity) -----

# check_tools_lock LOCK PKG: prints nothing and returns 0 when the lockfile's vercel
# equals the pinned version, every tar is >= 7.5.21, and every resolved entry comes
# from the npm registry with a sha512 integrity; otherwise prints the first problem.
check_tools_lock() {
  pinned=$(jq -r '.dependencies.vercel' "$2") || return 1
  jq -r --arg pinned "$pinned" '
    .packages as $p
    | if ($p["node_modules/vercel"].version // "") != $pinned then "vercel-version"
      elif ([$p | to_entries[] | select(.key | test("(^|/)node_modules/tar$"))
              | .value.version | split("-")[0] | split(".") | map(tonumber)
              | select(. < [7, 5, 21])] | length) > 0 then "tar-version"
      elif ([$p | to_entries[] | select(.value.resolved)
              | select((.value.resolved | startswith("https://registry.npmjs.org/") | not)
                       or ((.value.integrity // "") | startswith("sha512-") | not))]
            | length) > 0 then "resolved-or-integrity"
      else empty end' "$1"
}

TOOLS_LOCK="$ROOT/tools/package-lock.json"
TOOLS_PKG="$ROOT/tools/package.json"
if L23=$(check_tools_lock "$TOOLS_LOCK" "$TOOLS_PKG" 2>&1) && [ -z "$L23" ]; then
  ok "case23-tools-lockfile"
else
  bad "case23-tools-lockfile" "problem=[$L23]"
fi

# The check bites: an old tar, a moved vercel, or a foreign URL each fail it.
jq '(.packages | to_entries[] | select(.key | test("(^|/)node_modules/tar$")) | .key) as $k
    | .packages[$k].version = "7.5.7"' "$TOOLS_LOCK" >"$WORK/lock23-tar.json"
jq '.packages["node_modules/vercel"].version = "59.5.0"' "$TOOLS_LOCK" >"$WORK/lock23-vercel.json"
jq '.packages["node_modules/vercel"].resolved = "https://example.invalid/vercel.tgz"' \
  "$TOOLS_LOCK" >"$WORK/lock23-url.json"
for m in tar:tar-version vercel:vercel-version url:resolved-or-integrity; do
  L23=$(check_tools_lock "$WORK/lock23-${m%%:*}.json" "$TOOLS_PKG" 2>&1)
  if [ "$L23" = "${m#*:}" ]; then
    ok "case23-tools-lockfile-rejects-${m%%:*}"
  else
    bad "case23-tools-lockfile-rejects-${m%%:*}" "problem=[$L23] expected=[${m#*:}]"
  fi
done

## --- Case 24: tool-digest.sh ------------------------------------------------------

DIGEST="$ROOT/scripts/tool-digest.sh"
T24="$WORK/tree24"
mkdir -p "$T24/bin" "$T24/.git" "$T24/tools/node_modules/vercel" "$WORK/other24"
printf 'tool\n' >"$T24/bin/tool"
printf 'head\n' >"$T24/.git/HEAD"
printf 'v1\n' >"$T24/tools/node_modules/vercel/index.js"
ln -s bin/tool "$T24/link"
printf 'n\n' >"$WORK/other24/node"
mkdir -p "$WORK/other24/node_modules/vercel"
printf 'd1\n' >"$WORK/other24/node_modules/vercel/index.js"

digest24() {
  D24_OUT=$("$DIGEST" "$@" 2>"$WORK/d24err.tmp")
  D24_EXIT=$?
  D24_ERR=$(cat "$WORK/d24err.tmp")
}

# expect_digest NAME same|differs BASELINE
expect_digest() {
  digest24 "$T24" "$WORK/other24"
  if [ "$D24_EXIT" -ne 0 ] || [ -n "$D24_ERR" ] || ! [[ "$D24_OUT" =~ ^[0-9a-f]{64}$ ]]; then
    bad "$1" "out=[$D24_OUT] exit=$D24_EXIT err=[$D24_ERR]"
  elif { [ "$2" = same ] && [ "$D24_OUT" = "$3" ]; } || { [ "$2" = differs ] && [ "$D24_OUT" != "$3" ]; }; then
    ok "$1"
  else
    bad "$1" "digest=[$D24_OUT] baseline=[$3] expected=$2"
  fi
}

digest24 "$T24" "$WORK/other24"
BASE24=$D24_OUT
expect_digest case24-digest-stable same "$BASE24"

printf 'head2\n' >"$T24/.git/HEAD"
expect_digest case24-digest-ignores-git same "$BASE24"
printf 'v2\n' >"$T24/tools/node_modules/vercel/index.js"
expect_digest case24-digest-ignores-tools-node-modules same "$BASE24"

printf 'tampered\n' >"$T24/bin/tool"
expect_digest case24-digest-content-change differs "$BASE24"
printf 'tool\n' >"$T24/bin/tool"
expect_digest case24-digest-restored same "$BASE24"

printf 'new\n' >"$T24/bin/extra"
expect_digest case24-digest-new-file differs "$BASE24"
rm "$T24/bin/extra"

rm "$T24/link"
ln -s bin/extra "$T24/link"
expect_digest case24-digest-symlink-retarget differs "$BASE24"
rm "$T24/link"
ln -s bin/tool "$T24/link"

printf 'n2\n' >"$WORK/other24/node"
expect_digest case24-digest-second-dir differs "$BASE24"
printf 'n\n' >"$WORK/other24/node"

# Only tools/node_modules is skipped: node_modules of another digested dir
# (deploy-tools on the runner) is covered.
printf 'd2\n' >"$WORK/other24/node_modules/vercel/index.js"
expect_digest case24-digest-covers-other-node-modules differs "$BASE24"
printf 'd1\n' >"$WORK/other24/node_modules/vercel/index.js"

for args in missing none; do
  if [ "$args" = missing ]; then digest24 "$T24" "$WORK/no-such-dir"; else digest24; fi
  if [ "$D24_OUT" = "verify: FAIL tool-integrity" ] && [ "$D24_EXIT" -eq 1 ] && [ -z "$D24_ERR" ]; then
    ok "case24-digest-fail-$args"
  else
    bad "case24-digest-fail-$args" "out=[$D24_OUT] exit=$D24_EXIT err=[$D24_ERR]"
  fi
done

## --- Case 25: deploy-identity.sh ------------------------------------------------------
# Fixture provenance: the pinned vercel 59.25.4, run with the Deploy step's flags
# (`deploy --prebuilt --prod [--format json]`, non-TTY, no agent env) against a local
# stand-in for its API (--api http://127.0.0.1:PORT; nothing left the machine).
# With --format json its stdout is exactly one pretty-printed object from
# getDeploymentOutputJson(): id, url ("https://" + host), inspectorUrl, readyState,
# target, deploymentApiUrl. Without it, stdout is the bare URL with NO trailing newline
# (processDeployment: process.stdout.write(`https://${url}`)) and the non-TTY progress
# lines go to stderr, so a merged log reads "https://<host>.vercel.appQueued…".
# Identifiers below are synthetic.

IDENT="$ROOT/scripts/deploy-identity.sh"
FX_ID="dpl_Fx0000000000000000000000Example"
FX_HOST="example-project-abc123xyz-example-team.vercel.app"
IDENT_OK="deployment_id=$FX_ID
url=https://$FX_HOST"
IDENT_FAIL="stage vercel-deploy-identity: FAIL (exit 1)"

# fx_json FILE [JQ-UPDATE]: the real 59.25.4 --format json shape, optionally altered.
fx_json() {
  jq -n --arg id "$FX_ID" --arg host "$FX_HOST" '{
      id: $id,
      url: ("https://" + $host),
      inspectorUrl: "https://vercel.com/example-team/example-project/FxInspect",
      readyState: "READY",
      target: "production",
      deploymentApiUrl: ("https://api.vercel.com/v13/deployments/" + $id)
    } | '"${2:-.}" >"$1"
}

# ident_case NAME EXPECTED_STDOUT EXPECTED_EXIT [SCRIPT] FILE...
run_ident() {
  script=$1
  shift
  ID_OUT=$("$script" "$@" 2>"$WORK/iderr.tmp")
  ID_EXIT=$?
  ID_ERR=$(cat "$WORK/iderr.tmp")
}
ident_case() {
  name=$1 want=$2 want_exit=$3
  shift 3
  run_ident "$IDENT" "$@"
  if [ "$ID_OUT" = "$want" ] && [ "$ID_EXIT" -eq "$want_exit" ] && [ -z "$ID_ERR" ]; then
    ok "$name"
  else
    bad "$name" "out=[$ID_OUT] exit=$ID_EXIT err=[$ID_ERR]"
  fi
}

F25="$WORK/ident"
mkdir -p "$F25"

fx_json "$F25/valid.json"
ident_case case25-valid "$IDENT_OK" 0 "$F25/valid.json"

# Extra fields the CLI adds when present (buildMachine, warning) do not matter.
fx_json "$F25/extra.json" '. + {buildMachine: {cores: 4}, warning: "w"}'
ident_case case25-valid-extra-fields "$IDENT_OK" 0 "$F25/extra.json"

# The human-format output that broke the first promotion: merged stdout+stderr.
{
  printf 'Vercel CLI 59.25.4 (Node.js 24.0.0)\n'
  printf 'Retrieving project\342\200\246\n'
  printf 'Deploying example-team/example-project\n'
  printf '  Inspect         https://vercel.com/example-team/example-project/FxInspect\n'
  printf '  Production      https://%s\n' "$FX_HOST"
  printf 'https://%sQueued\342\200\246\n' "$FX_HOST"
  printf 'Building\342\200\246\n'
  printf '\033[2K\033[1A\033[2K\033[G  Production      https://%s\n' "$FX_HOST"
  printf 'Completing\342\200\246\n'
  printf '\342\226\262 Aliased         https://example.invalid\n\n'
  printf '\342\234\223 Ready in 41s\n'
} >"$F25/merged-human.log"
# Root cause reproduced: the old anchored grep finds nothing in that shape...
if ! grep -qE '^https://[a-z0-9.-]+\.vercel\.app$' "$F25/merged-human.log"; then
  ok "case25-old-grep-misses-merged-human-log"
else
  bad "case25-old-grep-misses-merged-human-log" "old grep matched"
fi
# ...and the new parser refuses it, and the human stdout alone (no newline), outright.
ident_case case25-merged-human-log "$IDENT_FAIL" 1 "$F25/merged-human.log"
printf 'https://%s' "$FX_HOST" >"$F25/human-stdout.txt"
ident_case case25-human-stdout "$IDENT_FAIL" 1 "$F25/human-stdout.txt"

# Informational text around the JSON on stdout is refused, not skipped.
{ printf 'Deploying\n'; cat "$F25/valid.json"; } >"$F25/text-before.json"
ident_case case25-text-before-json "$IDENT_FAIL" 1 "$F25/text-before.json"
{ cat "$F25/valid.json"; printf 'Done\n'; } >"$F25/text-after.json"
ident_case case25-text-after-json "$IDENT_FAIL" 1 "$F25/text-after.json"

ident_case case25-missing-file "$IDENT_FAIL" 1 "$F25/no-such.json"
ident_case case25-no-args "$IDENT_FAIL" 1
: >"$F25/empty.json"
ident_case case25-empty "$IDENT_FAIL" 1 "$F25/empty.json"
printf '{"id": "dpl_x",' >"$F25/invalid.json"
ident_case case25-invalid-json "$IDENT_FAIL" 1 "$F25/invalid.json"
fx_json "$F25/two.json"
fx_json "$F25/two-b.json" '.id = "dpl_Other" | .url = "https://other-example.vercel.app"'
cat "$F25/two-b.json" >>"$F25/two.json"
ident_case case25-multiple-objects "$IDENT_FAIL" 1 "$F25/two.json"
jq -s . "$F25/valid.json" >"$F25/array.json"
ident_case case25-array "$IDENT_FAIL" 1 "$F25/array.json"
# The agent/non-interactive payload wraps the object; not what the Deploy step asks for.
jq '{status: "ok", deployment: .}' "$F25/valid.json" >"$F25/wrapped.json"
ident_case case25-agent-wrapped "$IDENT_FAIL" 1 "$F25/wrapped.json"

# fail_json NAME JQ-UPDATE: the valid shape with one alteration must fail closed.
fail_json() {
  fx_json "$F25/$1.json" "$2"
  ident_case "case25-$1" "$IDENT_FAIL" 1 "$F25/$1.json"
}
fail_json missing-id 'del(.id)'
fail_json null-id '.id = null'
fail_json numeric-id '.id = 42'
fail_json id-no-prefix '.id = "Fx0000Example"'
fail_json id-bad-char '.id = "dpl_Fx00-00"'
fail_json id-trailing-newline '.id = "dpl_Fx0000\n"'
fail_json id-embedded-newline '.id = "dpl_Fx0000\nurl=https://evil.vercel.app"'
fail_json missing-url 'del(.url)'
fail_json url-not-vercel '.url = "https://example.com"'
fail_json url-vercel-suffix-trick '.url = "https://x.vercel.app.example.com"'
fail_json url-with-path '.url = "https://'"$FX_HOST"'/login"'
fail_json url-with-port '.url = "https://'"$FX_HOST"':8443"'
fail_json url-http '.url = "http://'"$FX_HOST"'"'
fail_json url-uppercase '.url = "https://Example-Project.vercel.app"'
fail_json url-prefixed '.url = "x https://'"$FX_HOST"'"'
fail_json url-bare-vercel-app '.url = "https://vercel.app"'
fail_json url-trailing-newline '.url = "https://'"$FX_HOST"'\n"'
fail_json target-preview '.target = "preview"'
fail_json target-null '.target = null'
fail_json target-missing 'del(.target)'
fail_json not-ready-building '.readyState = "BUILDING"'
fail_json not-ready-error '.readyState = "ERROR"'
fail_json not-ready-canceled '.readyState = "CANCELED"'
fail_json not-ready-missing 'del(.readyState)'

# Mutation proofs: weaken one check in a copy of the script; the named case must
# then be accepted (so that case is what guards the check).
# mutate NAME CASE-FIXTURE OLD NEW  (NEW empty and OLD a whole line: line removed)
mutate() {
  m="$WORK/ident-mut-$1.sh"
  if [ -z "$4" ]; then
    grep -vF -- "$3" "$IDENT" >"$m"
  else
    # awk via ENVIRON: a literal, first-match replacement on each line (awk -v and
    # ${var//} would both reinterpret the backslashes).
    MUT_OLD=$3 MUT_NEW=$4 awk '{
      i = index($0, ENVIRON["MUT_OLD"])
      if (i) $0 = substr($0, 1, i - 1) ENVIRON["MUT_NEW"] substr($0, i + length(ENVIRON["MUT_OLD"]))
      print
    }' "$IDENT" >"$m"
  fi
  chmod +x "$m"
  if cmp -s "$m" "$IDENT"; then
    bad "case25-mutation-$1" "mutation did not change the script"
    return
  fi
  run_ident "$m" "$F25/$2.json"
  if [ "$ID_EXIT" -eq 0 ] && [ "$ID_OUT" != "$IDENT_FAIL" ]; then
    ok "case25-mutation-$1-caught-by-$2"
  else
    bad "case25-mutation-$1" "mutated script still rejects $2: out=[$ID_OUT] exit=$ID_EXIT"
  fi
}
mutate no-ready-check not-ready-building 'and .readyState == "READY"' ''
mutate no-target-check target-preview 'and .target == "production"' ''
mutate host-end-unanchored url-with-path 'vercel\\.app\\z' 'vercel\\.app'
mutate host-start-unanchored url-prefixed '\\Ahttps://' 'https://'
mutate host-any-chars url-uppercase '[a-z0-9-]+(\\.[a-z0-9-]+)*' '[^/:]+'
mutate id-end-unanchored id-bad-char '[A-Za-z0-9]+\\z' '[A-Za-z0-9]+'

## --- Case 26: Deploy -> Verify public routes -> Record, end to end with stubs ---------
# The three steps' run: bodies are taken from the workflow itself and run the way the
# runner runs `shell: bash` (bash --noprofile --norc -eo pipefail).

WORKFLOW="$ROOT/.github/workflows/promote-production.yml"

# step_body STEP-NAME: prints that promote-job step's run: body.
step_body() {
  ruby -ryaml -e '
    step = YAML.load_file(ARGV[0])["jobs"]["promote"]["steps"].find { |s| s["name"] == ARGV[1] }
    abort "no step" unless step && step["run"]
    print step["run"]' "$WORKFLOW" "$1"
}

E26="$WORK/e2e"
mkdir -p "$E26/bodies" "$E26/bin"
for s in Deploy:deploy "Verify public routes:routes" "Record promotion:record"; do
  if ! step_body "${s%%:*}" >"$E26/bodies/${s#*:}.sh"; then
    bad "case26-extract-${s#*:}" "could not extract run body"
  fi
done

# The fake vercel: records its argv, writes the CLI's non-TTY progress to stderr and,
# per STUB_MODE, the --format json object (json), the human-format bare URL with no
# newline (human), or nothing and exit 1 (fail).
cat >"$E26/vercel-stub" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$@" >"$STUB_ARGS"
printf 'Retrieving project\342\200\246\nDeploying example-team/example-project\n' >&2
printf '  Production      https://%s\nQueued\342\200\246\nCompleting\342\200\246\n' "$STUB_HOST" >&2
case "$STUB_MODE" in
  json) cat "$STUB_JSON" ;;
  human) printf 'https://%s' "$STUB_HOST" ;;
  *) printf 'Error: deployment failed\n' >&2; exit 1 ;;
esac
STUB
chmod +x "$E26/vercel-stub"

# The fake curl: records the URL, answers 200 as --write-out '%{http_code}' would.
cat >"$E26/bin/curl" <<'STUB'
#!/usr/bin/env bash
for a in "$@"; do last=$a; done
printf '%s\n' "$last" >>"$CURL_LOG"
printf '200'
STUB
chmod +x "$E26/bin/curl"

# run_deploy MODE: runs the Deploy body in a fresh runner temp; sets RT, D_OUT, D_EXIT.
run_deploy() {
  RT=$(mktemp -d "$WORK/rt26.XXXXXX")
  mkdir -p "$RT/deploy-tools/node_modules/.bin" "$RT/src" "$RT/vercel-global"
  cp "$E26/vercel-stub" "$RT/deploy-tools/node_modules/.bin/vercel"
  : >"$RT/github_output"
  D_OUT=$(cd "$RT/src" && env RUNNER_TEMP="$RT" GITHUB_OUTPUT="$RT/github_output" \
    GITHUB_WORKSPACE="$ROOT" VERCEL_TOKEN=dummy VERCEL_ORG_ID=dummy VERCEL_PROJECT_ID=dummy \
    STUB_MODE="$1" STUB_JSON="$F25/valid.json" STUB_HOST="$FX_HOST" STUB_ARGS="$RT/args" \
    bash --noprofile --norc -eo pipefail "$E26/bodies/deploy.sh" 2>"$WORK/d26err.tmp")
  D_EXIT=$?
  D_ERR=$(cat "$WORK/d26err.tmp")
}

run_deploy json
WANT_ARGS="deploy
--prebuilt
--prod
--format
json
--global-config
$RT/vercel-global"
JSON26="$RT/controller-logs/vercel-deploy.json"
MODE26=$(find "$JSON26" -perm 600 2>/dev/null)
if [ "$D_EXIT" -eq 0 ] && [ -z "$D_ERR" ] \
  && [ "$D_OUT" = "stage vercel-deploy: ok
deploy: identified" ] \
  && [ "$(cat "$RT/github_output")" = "$IDENT_OK" ] \
  && [ "$(cat "$RT/args" 2>/dev/null)" = "$WANT_ARGS" ] \
  && [ "$MODE26" = "$JSON26" ] && cmp -s "$JSON26" "$F25/valid.json" \
  && grep -q 'Queued' "$RT/controller-logs/vercel-deploy.log" \
  && ! grep -q 'Queued' "$JSON26"; then
  ok "case26-deploy-identified"
else
  bad "case26-deploy-identified" "exit=$D_EXIT out=[$D_OUT] err=[$D_ERR] output=[$(cat "$RT/github_output")] mode=$MODE26 args=[$(cat "$RT/args" 2>/dev/null)]"
fi

# The produced url feeds Verify public routes (stub curl) and the id feeds Record.
URL26=$(sed -n 's/^url=//p' "$RT/github_output")
ID26=$(sed -n 's/^deployment_id=//p' "$RT/github_output")
: >"$RT/curl.log"
R_OUT=$(env PATH="$E26/bin:$PATH" CURL_LOG="$RT/curl.log" DEPLOY_URL="$URL26" \
  bash --noprofile --norc -eo pipefail "$E26/bodies/routes.sh" 2>&1)
R_EXIT=$?
if [ "$R_EXIT" -eq 0 ] && [ "$R_OUT" = "routes: ok" ] \
  && [ "$(cat "$RT/curl.log")" = "https://$FX_HOST/
https://$FX_HOST/api/health" ]; then
  ok "case26-routes-use-identified-url"
else
  bad "case26-routes-use-identified-url" "exit=$R_EXIT out=[$R_OUT] curl=[$(cat "$RT/curl.log")]"
fi

: >"$RT/summary"
REC_OUT=$(cd "$ROOT" && env GITHUB_STEP_SUMMARY="$RT/summary" RELEASE_TAG="v1.2.0-rc.1" \
  DEPLOYMENT_ID="$ID26" bash --noprofile --norc -eo pipefail "$E26/bodies/record.sh" 2>&1)
REC_EXIT=$?
if [ "$REC_EXIT" -eq 0 ] && [ -z "$REC_OUT" ] \
  && [ "$(tail -n 1 "$RT/summary")" = "deployment: $FX_ID" ] \
  && ! grep -q 'vercel\.app' "$RT/summary"; then
  ok "case26-record-has-deployment-not-url"
else
  bad "case26-record-has-deployment-not-url" "exit=$REC_EXIT out=[$REC_OUT] summary=[$(cat "$RT/summary")]"
fi

# The human-format output (what broke a first promotion of the controller this one is adapted from) and a failing CLI: FAIL line only,
# and no url in GITHUB_OUTPUT, so the routes step has nothing to run against.
for mode in human fail; do
  case "$mode" in
    human) want="stage vercel-deploy: ok
stage vercel-deploy-identity: FAIL (exit 1)" ;;
    *) want="stage vercel-deploy: FAIL (exit 1)" ;;
  esac
  run_deploy "$mode"
  if [ "$D_EXIT" -ne 0 ] && [ -z "$D_ERR" ] && [ "$D_OUT" = "$want" ] && ! [ -s "$RT/github_output" ]; then
    ok "case26-deploy-$mode-fails-closed"
  else
    bad "case26-deploy-$mode-fails-closed" "exit=$D_EXIT out=[$D_OUT] err=[$D_ERR] output=[$(cat "$RT/github_output")]"
  fi
done

## --- Case 19: real allowlist validates ----------------------------------------------
# The allowlist names the BWI source repository and every entry (possibly none) is
# well-formed; with no entries any tag is refused before a key is used.

if jq -e '
    (keys == ["releases", "source_repository"])
    and .source_repository == "iwmiwaplus/BWI"
    and (.releases | type) == "object"
    and ([.releases | to_entries[]
          | select((.key | test("\\Av[0-9]+\\.[0-9]+\\.[0-9]+(-rc\\.[0-9]+)?\\z") | not)
                   or ((.value | keys) != ["commit", "tag_object", "tree"])
                   or ([.value[] | test("\\A[0-9a-f]{40}\\z")] | all | not))]
         | length) == 0' "$ALLOWLIST_REAL" >/dev/null 2>&1; then
  ok "case19-real-allowlist"
else
  bad "case19-real-allowlist" "$(cat "$ALLOWLIST_REAL")"
fi

if [ "$(jq '.releases | length' "$ALLOWLIST_REAL")" -eq 0 ]; then
  run_verify "$ALLOWLIST_REAL" "v1.0.0"
  check_case "case19-empty-allowlist-refuses" "verify: FAIL not-allowlisted" 1
fi

## --- Case 27: workflow secrets are step-scoped ----------------------------------------
# Secrets appear only in a promote-job step's env, never in a run: body, a job- or
# workflow-level env, or the un-gated preflight job; and exactly the four expected
# secrets are used. No database stage exists.

W27=$(ruby -ryaml -e '
  w = YAML.load_file(ARGV[0])
  problems = []
  problems << "workflow-env" if w["env"]
  used = []
  w["jobs"].each do |jname, job|
    problems << "job-env-#{jname}" if job["env"]
    job["steps"].each do |st|
      problems << "secret-in-run-#{st["name"]}" if st["run"].to_s.include?("secrets.")
      problems << "secret-in-with-#{st["name"]}" if st["with"].to_s.include?("secrets.")
      (st["env"] || {}).each_value do |v|
        v.to_s.scan(/secrets\.([A-Z_]+)/) { |m| used << m[0]; problems << "secret-in-#{jname}" if jname != "promote" }
      end
    end
  end
  problems << "secret-set" if used.uniq.sort != %w[SOURCE_DEPLOY_KEY VERCEL_ORG_ID VERCEL_PROJECT_ID VERCEL_TOKEN]
  problems << "environment" if w["jobs"]["promote"]["environment"] != "production"
  problems << "concurrency" if w["concurrency"]["group"] != "promote-production"
  problems << "supabase" if File.read(ARGV[0]).downcase.include?("supabase")
  print problems.join(",")' "$WORKFLOW" 2>&1)
if [ -z "$W27" ]; then
  ok "case27-workflow-secrets-step-scoped"
else
  bad "case27-workflow-secrets-step-scoped" "problems=[$W27]"
fi

## --- Summary --------------------------------------------------------------------------

printf '\n%d passed, %d failed\n' "$PASS_COUNT" "$FAIL_COUNT"
if [ "$FAIL_COUNT" -gt 0 ]; then
  exit 1
fi
exit 0
