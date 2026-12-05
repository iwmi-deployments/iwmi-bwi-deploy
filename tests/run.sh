#!/usr/bin/env bash
#
# Self-contained test suite for every script in scripts/, the promote and health
# workflow step bodies and structure, the allow-lists, dependabot and the tools
# lockfile. Builds fixtures under mktemp -d and stubs vercel, curl and gh; nothing
# leaves the machine. Prints PASS/FAIL per case and exits non-zero if any case fails.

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
# Fixture provenance: the pinned vercel 68.4.0. On linux-x64 the launcher runs the
# native binary; its JavaScript is published as @vercel/cli-support 68.4.0, where
# `deploy --format json` writes getDeploymentOutputJson() (dist/commands/deploy/index.js):
#   {id, url: "https://"+host, productionUrl, inspectorUrl, readyState,
#    target: deployment.target ?? null, environment, deploymentApiUrl, ...optional}
# plus deploymentProtection (array or null). environment is getDeploymentEnvironment():
# a custom environment's slug, else "production" for target production, else "preview".
# The shape is read from that source, not captured from a live deploy. Without
# --format json, stdout is the bare URL with no trailing newline, so a merged log
# reads "https://<host>.vercel.appQueued…". Identifiers below are synthetic.

IDENT="$ROOT/scripts/deploy-identity.sh"
FX_ID="dpl_Fx0000000000000000000000Example"
FX_HOST="example-project-abc123xyz-example-team.vercel.app"
IDENT_OK="deployment_id=$FX_ID
url=https://$FX_HOST"
IDENT_FAIL="stage vercel-deploy-identity: FAIL (exit 1)"

# fx_json FILE [JQ-UPDATE]: the 68.4.0 production --format json shape, optionally altered.
fx_json() {
  jq -n --arg id "$FX_ID" --arg host "$FX_HOST" '{
      id: $id,
      url: ("https://" + $host),
      productionUrl: "https://example-project.vercel.app",
      inspectorUrl: "https://vercel.com/example-team/example-project/FxInspect",
      readyState: "READY",
      target: "production",
      environment: "production",
      deploymentApiUrl: ("https://api.vercel.com/v13/deployments/" + $id),
      deploymentProtection: null
    } | '"${2:-.}" >"$1"
}
# fx_preview FILE [JQ-UPDATE]: the same for a deploy without --prod.
fx_preview() {
  fx_json "$1" '.target = null | .environment = "preview" | .productionUrl = null
    | .deploymentProtection = ["sso"] | '"${2:-.}"
}

# run_ident SCRIPT ARG...; ident_case NAME EXPECTED_STDOUT EXPECTED_EXIT FILE [TARGET]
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
  if [ "$#" -eq 1 ]; then set -- "$1" production; fi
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
fx_preview "$F25/preview.json"
ident_case case25-staging-valid "$IDENT_OK" 0 "$F25/preview.json" staging
fx_preview "$F25/preview-target-word.json" '.target = "preview"'
ident_case case25-staging-target-preview-word "$IDENT_OK" 0 "$F25/preview-target-word.json" staging

# Each target refuses the other's deployment, and an unknown or missing target fails.
ident_case case25-production-refuses-preview "$IDENT_FAIL" 1 "$F25/preview.json" production
ident_case case25-staging-refuses-production "$IDENT_FAIL" 1 "$F25/valid.json" staging
ident_case case25-unknown-target "$IDENT_FAIL" 1 "$F25/valid.json" preview
run_ident "$IDENT" "$F25/valid.json"
if [ "$ID_OUT" = "$IDENT_FAIL" ] && [ "$ID_EXIT" -eq 1 ]; then
  ok "case25-missing-target"
else
  bad "case25-missing-target" "out=[$ID_OUT] exit=$ID_EXIT"
fi
fx_preview "$F25/preview-env-production.json" '.environment = "production"'
ident_case case25-staging-env-production "$IDENT_FAIL" 1 "$F25/preview-env-production.json" staging
fx_preview "$F25/preview-custom-env.json" '.environment = "qa"'
ident_case case25-staging-custom-env "$IDENT_FAIL" 1 "$F25/preview-custom-env.json" staging
fx_preview "$F25/preview-not-ready.json" '.readyState = "BUILDING"'
ident_case case25-staging-not-ready "$IDENT_FAIL" 1 "$F25/preview-not-ready.json" staging

# Extra fields the CLI adds when present (buildMachine, warnings) do not matter.
fx_json "$F25/extra.json" '. + {buildMachine: {cores: 4}, warnings: ["w"], aliasWarning: "w"}'
ident_case case25-valid-extra-fields "$IDENT_OK" 0 "$F25/extra.json"
# An error member (BUILD_ERROR, CHECKS_FAILED, ...) is refused even when READY.
fx_json "$F25/with-error.json" '. + {error: {name: "CHECKS_FAILED", message: "m"}}'
ident_case case25-error-member "$IDENT_FAIL" 1 "$F25/with-error.json"

# The human-format output that broke a first promotion of the reference controller.
{
  printf 'Vercel CLI 68.4.0\n'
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
if ! grep -qE '^https://[a-z0-9.-]+\.vercel\.app$' "$F25/merged-human.log"; then
  ok "case25-old-grep-misses-merged-human-log"
else
  bad "case25-old-grep-misses-merged-human-log" "old grep matched"
fi
ident_case case25-merged-human-log "$IDENT_FAIL" 1 "$F25/merged-human.log"
printf 'https://%s' "$FX_HOST" >"$F25/human-stdout.txt"
ident_case case25-human-stdout "$IDENT_FAIL" 1 "$F25/human-stdout.txt"

# Informational text around the JSON on stdout is refused, not skipped.
{ printf 'Deploying\n'; cat "$F25/valid.json"; } >"$F25/text-before.json"
ident_case case25-text-before-json "$IDENT_FAIL" 1 "$F25/text-before.json"
{ cat "$F25/valid.json"; printf 'Done\n'; } >"$F25/text-after.json"
ident_case case25-text-after-json "$IDENT_FAIL" 1 "$F25/text-after.json"

ident_case case25-missing-file "$IDENT_FAIL" 1 "$F25/no-such.json"
run_ident "$IDENT"
if [ "$ID_OUT" = "$IDENT_FAIL" ] && [ "$ID_EXIT" -eq 1 ]; then
  ok "case25-no-args"
else
  bad "case25-no-args" "out=[$ID_OUT] exit=$ID_EXIT"
fi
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
# The agent (non-interactive) payload wraps the object; not what the Deploy step asks for.
jq '{status: "ok", deployment: .}' "$F25/valid.json" >"$F25/wrapped.json"
ident_case case25-agent-wrapped "$IDENT_FAIL" 1 "$F25/wrapped.json"

# fail_json NAME JQ-UPDATE: the valid production shape with one alteration must fail closed.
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
fail_json env-preview '.environment = "preview"'
fail_json env-missing 'del(.environment)'
fail_json not-ready-building '.readyState = "BUILDING"'
fail_json not-ready-error '.readyState = "ERROR"'
fail_json not-ready-canceled '.readyState = "CANCELED"'
fail_json not-ready-missing 'del(.readyState)'

# Mutation proofs: weaken one check in a copy of the script; the named case must
# then be accepted (so that case is what guards the check).
# mutate NAME CASE-FIXTURE OLD NEW [TARGET]  (NEW empty and OLD a whole line: line removed)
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
  run_ident "$m" "$F25/$2.json" "${5:-production}"
  if [ "$ID_EXIT" -eq 0 ] && [ "$ID_OUT" != "$IDENT_FAIL" ]; then
    ok "case25-mutation-$1-caught-by-$2"
  else
    bad "case25-mutation-$1" "mutated script still rejects $2: out=[$ID_OUT] exit=$ID_EXIT"
  fi
}
mutate no-ready-check not-ready-building 'and .readyState == "READY"' ''
mutate no-target-check target-preview 'then .target == "production" and' 'then true and'
mutate no-env-check env-preview 'and .environment == "production"' 'and true'
mutate no-staging-env-check preview-env-production 'and .environment == "preview" end' 'and true end' staging
mutate no-error-check with-error 'and (has("error") | not)' ''
mutate host-end-unanchored url-with-path 'vercel\\.app\\z' 'vercel\\.app'
mutate host-start-unanchored url-prefixed '\\Ahttps://' 'https://'
mutate host-any-chars url-uppercase '[a-z0-9-]+(\\.[a-z0-9-]+)*' '[^/:]+'
mutate id-end-unanchored id-bad-char '[A-Za-z0-9]+\\z' '[A-Za-z0-9]+'

## --- Case 28: inspect-identity.sh ----------------------------------------------------
# Shape: `vercel inspect <host> --format json`, printJson() in @vercel/cli-support 68.4.0
# dist/commands-deployments.js: {id, name, url (host), target, readyState, createdAt, ...}.

INSPECT="$ROOT/scripts/inspect-identity.sh"
INSPECT_FAIL="stage vercel-inspect-identity: FAIL (exit 1)"
fx_inspect() {
  jq -n --arg id "$FX_ID" --arg host "$FX_HOST" '{
      id: $id, name: "example-project", url: $host, target: "production",
      readyState: "READY", createdAt: 1700000000000,
      aliases: ["example-project.vercel.app"], contextName: "example-team"
    } | '"${2:-.}" >"$1"
}
inspect_case() {
  ID_OUT=$("$INSPECT" "$3" 2>"$WORK/inerr.tmp")
  ID_EXIT=$?
  if [ "$ID_OUT" = "$2" ] && { [ "$2" = "$INSPECT_FAIL" ] || [ "$ID_EXIT" -eq 0 ]; } \
    && ! [ -s "$WORK/inerr.tmp" ]; then
    ok "case28-$1"
  else
    bad "case28-$1" "out=[$ID_OUT] exit=$ID_EXIT"
  fi
}
fx_inspect "$F25/inspect.json"
inspect_case valid "deployment_id=$FX_ID" "$F25/inspect.json"
fx_inspect "$F25/inspect-preview.json" '.target = "preview"'
inspect_case preview "$INSPECT_FAIL" "$F25/inspect-preview.json"
fx_inspect "$F25/inspect-building.json" '.readyState = "BUILDING"'
inspect_case not-ready "$INSPECT_FAIL" "$F25/inspect-building.json"
fx_inspect "$F25/inspect-badid.json" '.id = "dpl_x\nother"'
inspect_case bad-id "$INSPECT_FAIL" "$F25/inspect-badid.json"
inspect_case missing "$INSPECT_FAIL" "$F25/none.json"
{ cat "$F25/inspect.json"; cat "$F25/inspect.json"; } >"$F25/inspect-two.json"
inspect_case two-objects "$INSPECT_FAIL" "$F25/inspect-two.json"

## --- Case 26: promote job step bodies, end to end with stubs --------------------------
# Bodies are taken from the workflow itself and run the way the runner runs
# `shell: bash` (bash --noprofile --norc -eo pipefail).

WORKFLOW="$ROOT/.github/workflows/promote-production.yml"
HEALTH_WORKFLOW="$ROOT/.github/workflows/health.yml"

# step_body STEP-NAME [JOB] [WORKFLOW]: prints that step's run: body.
step_body() {
  ruby -ryaml -e '
    step = YAML.load_file(ARGV[0])["jobs"][ARGV[2]]["steps"].find { |s| s["name"] == ARGV[1] }
    abort "no step" unless step && step["run"]
    print step["run"]' "${3:-$WORKFLOW}" "$1" "${2:-promote}"
}

E26="$WORK/e2e"
mkdir -p "$E26/bodies" "$E26/bin"
for s in Deploy:deploy "Verify production routes:routes" "Verify staging routes:staging-routes" \
  "Roll back production:rollback" "Record previous production:previous" \
  "Confirm production alias:alias" "Check deployment configuration:config" \
  "Record promotion:record" "Build:build" "Pull Vercel configuration:pull"; do
  if ! step_body "${s%%:*}" >"$E26/bodies/${s#*:}.sh"; then
    bad "case26-extract-${s#*:}" "could not extract run body"
  fi
done

# The fake vercel: records its argv; for deploy writes the CLI's non-TTY progress to
# stderr and, per STUB_MODE, the --format json object (json), the human-format bare
# URL with no newline (human), or nothing and exit 1 (fail). inspect prints
# STUB_INSPECT; rollback exits STUB_ROLLBACK_EXIT; anything else succeeds.
cat >"$E26/vercel-stub" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$@" >>"$STUB_ARGS"
printf -- '--\n' >>"$STUB_ARGS"
case "$1" in
  inspect) [ -n "${STUB_INSPECT:-}" ] || exit 1; cat "$STUB_INSPECT"; exit 0 ;;
  rollback) printf 'Rolling back\n' >&2; exit "${STUB_ROLLBACK_EXIT:-0}" ;;
  deploy) ;;
  *) exit 0 ;;
esac
printf 'Retrieving project\342\200\246\nDeploying example-team/example-project\n' >&2
printf '  Production      https://%s\nQueued\342\200\246\nCompleting\342\200\246\n' "$STUB_HOST" >&2
case "$STUB_MODE" in
  json) cat "$STUB_JSON" ;;
  human) printf 'https://%s' "$STUB_HOST" ;;
  *) printf 'Error: deployment failed\n' >&2; exit 1 ;;
esac
STUB
chmod +x "$E26/vercel-stub"

# The fake curl: records its argv (one line per call) and the -H @file contents
# and mode; answers per STUB_CODES ("path=code ..."; default 200) as
# --write-out '%{http_code}' would, and writes STUB_HEADERS for --dump-header.
cat >"$E26/bin/curl" <<'STUB'
#!/usr/bin/env bash
printf '%s ' "$@" >>"$CURL_LOG"
printf '\n' >>"$CURL_LOG"
url="" dump="" prev=""
for a in "$@"; do
  case "$prev" in
    --dump-header) dump=$a ;;
    -H) case "$a" in @*) f=${a#@}
          printf 'mode=%s %s\n' "$(stat -c %a "$f" 2>/dev/null || stat -f %Lp "$f")" "$(cat "$f")" >>"$CURL_HEADERS" ;;
        esac ;;
  esac
  prev=$a
  url=$a
done
if [ -n "$dump" ]; then cat "${STUB_HEADERS:-/dev/null}" >"$dump"; exit 0; fi
path="/${url#https://*/}"
[ "$path" = "/$url" ] && path=/
code=200
for pair in ${STUB_CODES:-}; do
  [ "${pair%%=*}" = "$path" ] && code=${pair#*=}
done
printf '%s' "$code"
STUB
chmod +x "$E26/bin/curl"
printf 'HTTP/2 200\r\nx-content-type-options: nosniff\r\nx-frame-options: DENY\r\nstrict-transport-security: max-age=63072000; includeSubDomains; preload\r\nreferrer-policy: strict-origin-when-cross-origin\r\n\r\n' >"$E26/good-headers"

# new_rt: a fresh runner temp with stub CLIs in both tool copies; sets RT.
new_rt() {
  RT=$(mktemp -d "$WORK/rt26.XXXXXX")
  mkdir -p "$RT/deploy-tools/node_modules/.bin" "$RT/src" "$RT/vercel-global" \
    "$RT/ws/tools/node_modules/.bin" "$RT/ws/scripts"
  cp "$E26/vercel-stub" "$RT/deploy-tools/node_modules/.bin/vercel"
  cp "$E26/vercel-stub" "$RT/ws/tools/node_modules/.bin/vercel"
  cp "$ROOT"/scripts/*.sh "$RT/ws/scripts/"
  : >"$RT/github_output"
  : >"$RT/args"
  : >"$RT/curl.log"
  : >"$RT/curl-headers"
}

# run_body BODY [VAR=VALUE...]: runs a step body in $RT/src; sets B_OUT, B_EXIT, B_ERR.
run_body() {
  body=$1
  shift
  B_OUT=$(cd "$RT/src" && env PATH="$E26/bin:$PATH" RUNNER_TEMP="$RT" GITHUB_OUTPUT="$RT/github_output" \
    GITHUB_WORKSPACE="$RT/ws" VERCEL_TOKEN=dummy VERCEL_ORG_ID=dummy VERCEL_PROJECT_ID=dummy \
    STUB_JSON="$F25/valid.json" STUB_HOST="$FX_HOST" STUB_ARGS="$RT/args" \
    CURL_LOG="$RT/curl.log" CURL_HEADERS="$RT/curl-headers" STUB_HEADERS="$E26/good-headers" \
    ALIAS_RETRY_SECONDS=0 ROUTES_RETRY_SECONDS=0 HEALTH_RETRY_SECONDS=0 \
    "$@" bash --noprofile --norc -eo pipefail "$E26/bodies/$body.sh" 2>"$WORK/b26err.tmp")
  B_EXIT=$?
  B_ERR=$(cat "$WORK/b26err.tmp")
}

# Deploy, production: --prod, identity checked for production.
new_rt
run_body deploy TARGET=production STUB_MODE=json
WANT_ARGS="deploy
--prebuilt
--prod
--format
json
--global-config
$RT/vercel-global
--"
JSON26="$RT/controller-logs/vercel-deploy.json"
MODE26=$(find "$JSON26" -perm 600 2>/dev/null)
if [ "$B_EXIT" -eq 0 ] && [ -z "$B_ERR" ] \
  && [ "$B_OUT" = "stage vercel-deploy: ok
deploy: identified" ] \
  && [ "$(cat "$RT/github_output")" = "$IDENT_OK" ] \
  && [ "$(cat "$RT/args")" = "$WANT_ARGS" ] \
  && [ "$MODE26" = "$JSON26" ] && cmp -s "$JSON26" "$F25/valid.json" \
  && grep -q 'Queued' "$RT/controller-logs/vercel-deploy.log" \
  && ! grep -q 'Queued' "$JSON26"; then
  ok "case26-deploy-production-identified"
else
  bad "case26-deploy-production-identified" "exit=$B_EXIT out=[$B_OUT] err=[$B_ERR] output=[$(cat "$RT/github_output")] mode=$MODE26 args=[$(cat "$RT/args")]"
fi
URL26=$(sed -n 's/^url=//p' "$RT/github_output")
ID26=$(sed -n 's/^deployment_id=//p' "$RT/github_output")

# Deploy, staging: no --prod, identity checked for a preview.
new_rt
run_body deploy TARGET=staging STUB_MODE=json STUB_JSON="$F25/preview.json"
if [ "$B_EXIT" -eq 0 ] && [ "$(cat "$RT/github_output")" = "$IDENT_OK" ] \
  && [ "$(cat "$RT/args")" = "deploy
--prebuilt
--format
json
--global-config
$RT/vercel-global
--" ]; then
  ok "case26-deploy-staging-no-prod"
else
  bad "case26-deploy-staging-no-prod" "exit=$B_EXIT out=[$B_OUT] args=[$(cat "$RT/args")]"
fi
# A production deployment returned to a staging run, and vice versa, fail closed.
new_rt
run_body deploy TARGET=staging STUB_MODE=json
S26A="$B_OUT/$B_EXIT/$(cat "$RT/github_output")"
new_rt
run_body deploy TARGET=production STUB_MODE=json STUB_JSON="$F25/preview.json"
S26B="$B_OUT/$B_EXIT/$(cat "$RT/github_output")"
WANT26="stage vercel-deploy: ok
$IDENT_FAIL/1/"
if [ "$S26A" = "$WANT26" ] && [ "$S26B" = "$WANT26" ]; then
  ok "case26-deploy-target-mismatch-fails-closed"
else
  bad "case26-deploy-target-mismatch-fails-closed" "a=[$S26A] b=[$S26B]"
fi
new_rt
run_body deploy TARGET=preview STUB_MODE=json
if [ "$B_EXIT" -ne 0 ] && [ ! -s "$RT/args" ]; then
  ok "case26-deploy-unknown-target-refused"
else
  bad "case26-deploy-unknown-target-refused" "exit=$B_EXIT args=[$(cat "$RT/args")]"
fi

# The human-format output and a failing CLI: FAIL line only, no url in GITHUB_OUTPUT.
for mode in human fail; do
  case "$mode" in
    human) want="stage vercel-deploy: ok
$IDENT_FAIL" ;;
    *) want="stage vercel-deploy: FAIL (exit 1)" ;;
  esac
  new_rt
  run_body deploy TARGET=production STUB_MODE="$mode"
  if [ "$B_EXIT" -ne 0 ] && [ -z "$B_ERR" ] && [ "$B_OUT" = "$want" ] && ! [ -s "$RT/github_output" ]; then
    ok "case26-deploy-$mode-fails-closed"
  else
    bad "case26-deploy-$mode-fails-closed" "exit=$B_EXIT out=[$B_OUT] err=[$B_ERR] output=[$(cat "$RT/github_output")]"
  fi
done

# Pull and Build: the environment and --prod follow the target.
for t in production staging; do
  new_rt
  run_body pull TARGET="$t"
  P_ARGS=$(cat "$RT/args")
  : >"$RT/args"
  : >"$RT/gh_env"
  B_OUT=$(cd "$RT/src" && env PATH="$E26/bin:$PATH" RUNNER_TEMP="$RT" GITHUB_WORKSPACE="$RT/ws" \
    GITHUB_ENV="$RT/gh_env" GITHUB_PATH="$RT/gh_env" GITHUB_OUTPUT="$RT/gh_env" \
    GITHUB_STEP_SUMMARY="$RT/gh_env" STUB_ARGS="$RT/args" TARGET="$t" \
    bash --noprofile --norc -eo pipefail "$E26/bodies/build.sh" 2>&1)
  BU_ARGS=$(cat "$RT/args")
  case "$t" in
    production) wp="pull
--yes
--environment=production
--"; wb="build
--prod
--" ;;
    *) wp="pull
--yes
--environment=preview
--"; wb="build
--" ;;
  esac
  if [ "$P_ARGS" = "$wp" ] && [ "$BU_ARGS" = "$wb" ]; then
    ok "case26-pull-build-$t"
  else
    bad "case26-pull-build-$t" "pull=[$P_ARGS] build=[$BU_ARGS]"
  fi
done

# Record previous production: inspects the production host, records its id.
fx_inspect "$F25/prev.json" '.id = "dpl_Previous0001"'
new_rt
run_body previous PRODUCTION_URL="https://example-project.vercel.app" STUB_INSPECT="$F25/prev.json"
if [ "$B_EXIT" -eq 0 ] && [ "$(cat "$RT/github_output")" = "previous_deployment_id=dpl_Previous0001" ] \
  && [ "$B_OUT" = "stage vercel-inspect-previous: ok
previous: recorded" ] \
  && [ "$(cat "$RT/args")" = "inspect
example-project.vercel.app
--format
json
--" ]; then
  ok "case26-previous-recorded"
else
  bad "case26-previous-recorded" "exit=$B_EXIT out=[$B_OUT] output=[$(cat "$RT/github_output")] args=[$(cat "$RT/args")]"
fi
for u in "" "http://example-project.vercel.app" "https://example-project.vercel.app/x"; do
  new_rt
  run_body previous PRODUCTION_URL="$u" STUB_INSPECT="$F25/prev.json"
  if [ "$B_EXIT" -ne 0 ] && [ "$B_OUT" = "verify: FAIL production-url-invalid" ] && [ ! -s "$RT/args" ]; then
    ok "case26-previous-url-refused-[$u]"
  else
    bad "case26-previous-url-refused-[$u]" "exit=$B_EXIT out=[$B_OUT]"
  fi
done
new_rt
run_body previous PRODUCTION_URL="https://example-project.vercel.app" STUB_INSPECT="$F25/inspect-preview.json"
if [ "$B_EXIT" -ne 0 ] && [ "$B_OUT" = "stage vercel-inspect-previous: ok
$INSPECT_FAIL" ] && [ ! -s "$RT/github_output" ]; then
  ok "case26-previous-not-production-fails"
else
  bad "case26-previous-not-production-fails" "exit=$B_EXIT out=[$B_OUT]"
fi

# Confirm production alias: the production host must now serve the new deployment.
new_rt
run_body alias PRODUCTION_URL="https://example-project.vercel.app" DEPLOYMENT_ID="$FX_ID" \
  STUB_INSPECT="$F25/inspect.json"
if [ "$B_EXIT" -eq 0 ] && [ "$B_OUT" = "alias: ok" ] && grep -qx -- "--global-config" "$RT/args"; then
  ok "case26-alias-confirmed"
else
  bad "case26-alias-confirmed" "exit=$B_EXIT out=[$B_OUT] args=[$(cat "$RT/args")]"
fi
new_rt
run_body alias PRODUCTION_URL="https://example-project.vercel.app" DEPLOYMENT_ID="$FX_ID" \
  STUB_INSPECT="$F25/prev.json"
if [ "$B_EXIT" -ne 0 ] && [ "$B_OUT" = "verify: FAIL alias-not-updated" ] \
  && [ "$(grep -c '^inspect$' "$RT/args")" -eq 6 ]; then
  ok "case26-alias-not-updated-fails"
else
  bad "case26-alias-not-updated-fails" "exit=$B_EXIT out=[$B_OUT]"
fi

# Verify production routes: PRODUCTION_URL (not the deployment URL), / and /api/health.
new_rt
run_body routes PRODUCTION_URL="https://example-project.vercel.app" DEPLOY_URL="$URL26"
if [ "$B_EXIT" -eq 0 ] && [ "$B_OUT" = "routes: ok" ] \
  && grep -q 'https://example-project.vercel.app/ *$' "$RT/curl.log" \
  && grep -q 'https://example-project.vercel.app/api/health *$' "$RT/curl.log" \
  && ! grep -q "$FX_HOST" "$RT/curl.log"; then
  ok "case26-production-routes-use-production-url"
else
  bad "case26-production-routes-use-production-url" "exit=$B_EXIT out=[$B_OUT] curl=[$(cat "$RT/curl.log")]"
fi
new_rt
run_body routes PRODUCTION_URL="https://example-project.vercel.app" STUB_CODES="/api/health=500"
if [ "$B_EXIT" -ne 0 ] && [ "$B_OUT" = "route / 200
route /api/health 500
headers: ok
routes: FAIL" ] && [ "$(grep -c '/api/health' "$RT/curl.log")" -eq 3 ]; then
  ok "case26-production-routes-500-fails-after-retries"
else
  bad "case26-production-routes-500-fails-after-retries" "exit=$B_EXIT out=[$B_OUT]"
fi
for u in "" "http://example-project.vercel.app"; do
  new_rt
  run_body routes PRODUCTION_URL="$u"
  if [ "$B_EXIT" -ne 0 ] && [ "$B_OUT" = "verify: FAIL production-url-invalid
routes: FAIL" ] && [ ! -s "$RT/curl.log" ]; then
    ok "case26-production-routes-url-refused-[$u]"
  else
    bad "case26-production-routes-url-refused-[$u]" "exit=$B_EXIT out=[$B_OUT]"
  fi
done

# Roll back production: rollback to the recorded previous id; only the fixed lines.
new_rt
run_body rollback PREVIOUS_ID="dpl_Previous0001"
if [ "$B_EXIT" -eq 1 ] && [ -z "$B_ERR" ] && [ "$B_OUT" = "rollback: ok" ] \
  && [ "$(cat "$RT/args")" = "rollback
dpl_Previous0001
--yes
--timeout
5m
--global-config
$RT/vercel-global
--" ]; then
  ok "case26-rollback-ok-and-job-fails"
else
  bad "case26-rollback-ok-and-job-fails" "exit=$B_EXIT out=[$B_OUT] err=[$B_ERR] args=[$(cat "$RT/args")]"
fi
new_rt
run_body rollback PREVIOUS_ID="dpl_Previous0001" STUB_ROLLBACK_EXIT=1
if [ "$B_EXIT" -eq 1 ] && [ "$B_OUT" = "rollback: FAIL" ] && [ -z "$B_ERR" ]; then
  ok "case26-rollback-cli-failure"
else
  bad "case26-rollback-cli-failure" "exit=$B_EXIT out=[$B_OUT] err=[$B_ERR]"
fi
for p in "" "dpl_x;id" "--help"; do
  new_rt
  run_body rollback PREVIOUS_ID="$p"
  if [ "$B_EXIT" -eq 1 ] && [ "$B_OUT" = "rollback: FAIL" ] && [ ! -s "$RT/args" ]; then
    ok "case26-rollback-bad-previous-[$p]"
  else
    bad "case26-rollback-bad-previous-[$p]" "exit=$B_EXIT out=[$B_OUT] args=[$(cat "$RT/args")]"
  fi
done

# Verify staging routes: deployment URL, bypass header from a 600 file, never in argv.
BYPASS="FxBypassSecret0123456789abcdefAB"
new_rt
run_body staging-routes DEPLOY_URL="$URL26" VERCEL_AUTOMATION_BYPASS_SECRET="$BYPASS"
LEFT26=$(find "$RT" -maxdepth 1 -name 'bypass.*')
if [ "$B_EXIT" -eq 0 ] && [ "$B_OUT" = "routes: ok" ] && [ -z "$B_ERR" ] \
  && ! grep -q "$BYPASS" "$RT/curl.log" \
  && [ "$(sort -u "$RT/curl-headers")" = "mode=600 x-vercel-protection-bypass: $BYPASS" ] \
  && [ "$(grep -c "" "$RT/curl-headers")" -eq 2 ] \
  && grep -q "https://$FX_HOST/ *\$" "$RT/curl.log" \
  && grep -q "https://$FX_HOST/api/health *\$" "$RT/curl.log" \
  && [ -z "$LEFT26" ]; then
  ok "case26-staging-routes-bypass-from-file"
else
  bad "case26-staging-routes-bypass-from-file" "exit=$B_EXIT out=[$B_OUT] headers=[$(cat "$RT/curl-headers")] left=[$LEFT26]"
fi
new_rt
run_body staging-routes DEPLOY_URL="$URL26" VERCEL_AUTOMATION_BYPASS_SECRET="$BYPASS" STUB_CODES="/=401"
if [ "$B_EXIT" -ne 0 ] && [ "$B_OUT" = "routes: FAIL / 401" ] && ! printf '%s' "$B_OUT$B_ERR" | grep -q "$BYPASS"; then
  ok "case26-staging-routes-401-fails"
else
  bad "case26-staging-routes-401-fails" "exit=$B_EXIT out=[$B_OUT]"
fi
for s in "" "short" "$(printf 'FxBypassSecret0123456789\nx-evil: 1')"; do
  new_rt
  run_body staging-routes DEPLOY_URL="$URL26" VERCEL_AUTOMATION_BYPASS_SECRET="$s"
  if [ "$B_EXIT" -ne 0 ] && [ "$B_OUT" = "verify: FAIL deployment-config-missing" ] && [ ! -s "$RT/curl.log" ]; then
    ok "case26-staging-routes-bad-secret-refused"
  else
    bad "case26-staging-routes-bad-secret-refused" "exit=$B_EXIT out=[$B_OUT]"
  fi
done

# Check deployment configuration: per-target secrets and PRODUCTION_URL.
# cfg NAME WANT_OUT [VAR=VALUE...] (the four common secrets are set unless overridden)
cfg() {
  name=$1 want=$2
  shift 2
  C_OUT=$(cd "$ROOT" && env -i PATH="$PATH" SOURCE_DEPLOY_KEY=k VERCEL_TOKEN=t VERCEL_ORG_ID=o \
    VERCEL_PROJECT_ID=p "$@" bash --noprofile --norc -eo pipefail "$E26/bodies/config.sh" 2>&1)
  C_EXIT=$?
  if [ "$C_OUT" = "$want" ] && { [ "$want" = "config: ok" ] && [ "$C_EXIT" -eq 0 ] || [ "$C_EXIT" -ne 0 ]; }; then
    ok "case26-config-$name"
  else
    bad "case26-config-$name" "exit=$C_EXIT out=[$C_OUT]"
  fi
}
cfg production-ok "config: ok" TARGET=production PRODUCTION_URL=https://example-project.vercel.app
cfg production-no-url "verify: FAIL production-url-invalid" TARGET=production
cfg production-http-url "verify: FAIL production-url-invalid" TARGET=production PRODUCTION_URL=http://example-project.vercel.app
cfg production-no-token "verify: FAIL deployment-config-missing" TARGET=production PRODUCTION_URL=https://example-project.vercel.app VERCEL_TOKEN=
cfg production-no-key "verify: FAIL deployment-config-missing" TARGET=production PRODUCTION_URL=https://example-project.vercel.app SOURCE_DEPLOY_KEY=
cfg staging-ok "config: ok" TARGET=staging VERCEL_AUTOMATION_BYPASS_SECRET="$BYPASS"
cfg staging-no-bypass "verify: FAIL deployment-config-missing" TARGET=staging
cfg staging-no-secrets "verify: FAIL deployment-config-missing" TARGET=staging VERCEL_AUTOMATION_BYPASS_SECRET="$BYPASS" VERCEL_PROJECT_ID=

# Record promotion: the deployment id, never the URL.
: >"$RT/summary"
REC_OUT=$(cd "$ROOT" && env GITHUB_STEP_SUMMARY="$RT/summary" RELEASE_TAG="v1.0.0" TARGET=production \
  DEPLOYMENT_ID="$ID26" bash --noprofile --norc -eo pipefail "$E26/bodies/record.sh" 2>&1)
REC_EXIT=$?
if [ "$REC_EXIT" -eq 0 ] && [ -z "$REC_OUT" ] \
  && [ "$(head -n 1 "$RT/summary")" = "target: production" ] \
  && [ "$(tail -n 1 "$RT/summary")" = "deployment: $FX_ID" ] \
  && ! grep -q 'vercel\.app' "$RT/summary"; then
  ok "case26-record-has-deployment-not-url"
else
  bad "case26-record-has-deployment-not-url" "exit=$REC_EXIT out=[$REC_OUT] summary=[$(cat "$RT/summary")]"
fi

## --- Case 29: check-target.sh --------------------------------------------------------

TARGET_SH="$ROOT/scripts/check-target.sh"
# tgt NAME WANT TARGET TAG [STAGING_ENABLED]
tgt() {
  T_OUT=$(env -u STAGING_ENABLED ${5:+STAGING_ENABLED="$5"} "$TARGET_SH" "$3" "$4" 2>&1)
  T_EXIT=$?
  if [ "$T_OUT" = "$2" ] && { [ "$2" = "target: ok" ] && [ "$T_EXIT" -eq 0 ] || [ "$T_EXIT" -eq 1 ]; }; then
    ok "case29-$1"
  else
    bad "case29-$1" "exit=$T_EXIT out=[$T_OUT] expected=[$2]"
  fi
}
tgt production-plain "target: ok" production v1.2.3
tgt production-rc "verify: FAIL tag-not-for-target" production v1.2.3-rc.1
tgt production-junk "verify: FAIL tag-not-for-target" production "v1.2.3;id"
tgt production-ignores-staging-flag "target: ok" production v1.2.3 false
tgt staging-rc "target: ok" staging v1.2.3-rc.4 true
tgt staging-plain "verify: FAIL tag-not-for-target" staging v1.2.3 true
tgt staging-not-configured "verify: FAIL staging-not-configured" staging v1.2.3-rc.4
tgt staging-flag-not-true "verify: FAIL staging-not-configured" staging v1.2.3-rc.4 yes
tgt unknown-target "verify: FAIL invalid-target" preview v1.2.3 true
tgt empty-target "verify: FAIL invalid-target" "" v1.2.3 true
T_OUT=$("$TARGET_SH" production 2>&1)
if [ "$?" -eq 1 ] && [ "$T_OUT" = "verify: FAIL invalid-target" ]; then
  ok "case29-missing-tag"
else
  bad "case29-missing-tag" "out=[$T_OUT]"
fi

## --- Case 30: check-native.sh and the native binary in the lockfile -------------------

NATIVE_SH="$ROOT/scripts/check-native.sh"
N30="$WORK/native"
mk_native() {
  rm -rf "$N30"
  mkdir -p "$N30/node_modules/vercel" "$N30/node_modules/@vercel/vc-native-linux-x64/bin"
  printf '{"version":"%s"}\n' "$1" >"$N30/node_modules/vercel/package.json"
  printf '{"version":"%s"}\n' "$2" >"$N30/node_modules/@vercel/vc-native-linux-x64/package.json"
  printf 'bin\n' >"$N30/node_modules/@vercel/vc-native-linux-x64/bin/vercel"
  chmod +x "$N30/node_modules/@vercel/vc-native-linux-x64/bin/vercel"
}
native_case() {
  N_OUT=$("$NATIVE_SH" "$N30" 2>&1)
  N_EXIT=$?
  if [ "$N_OUT" = "$2" ] && { [ "$2" = "native: ok" ] && [ "$N_EXIT" -eq 0 ] || [ "$N_EXIT" -eq 1 ]; }; then
    ok "case30-$1"
  else
    bad "case30-$1" "exit=$N_EXIT out=[$N_OUT]"
  fi
}
NATIVE_FAIL="verify: FAIL tool-integrity"
mk_native 68.4.0 68.4.0
native_case ok "native: ok"
mk_native 68.4.0 68.3.0
native_case version-mismatch "$NATIVE_FAIL"
mk_native 68.4.0 68.4.0
rm -rf "$N30/node_modules/@vercel/vc-native-linux-x64"
native_case missing-package "$NATIVE_FAIL"
mk_native 68.4.0 68.4.0
chmod -x "$N30/node_modules/@vercel/vc-native-linux-x64/bin/vercel"
native_case not-executable "$NATIVE_FAIL"
mk_native 68.4.0 68.4.0
rm "$N30/node_modules/@vercel/vc-native-linux-x64/bin/vercel"
ln -s /bin/sh "$N30/node_modules/@vercel/vc-native-linux-x64/bin/vercel"
native_case symlinked-binary "$NATIVE_FAIL"

# The lockfile pins the linux-x64 glibc binary package at the CLI's version, from
# the registry with sha512 integrity, so npm ci --ignore-scripts installs it.
if jq -e --arg v "$(jq -r .dependencies.vercel "$TOOLS_PKG")" '
    .packages["node_modules/@vercel/vc-native-linux-x64"] as $n
    | $n.version == $v and ($n.integrity | startswith("sha512-"))
      and $n.resolved == "https://registry.npmjs.org/@vercel/vc-native-linux-x64/-/vc-native-linux-x64-\($v).tgz"
      and $n.os == ["linux"] and $n.cpu == ["x64"] and $n.libc == ["glibc"]
      and (.packages["node_modules/vercel"].optionalDependencies["@vercel/vc-native-linux-x64"] == $v)' \
  "$TOOLS_LOCK" >/dev/null; then
  ok "case30-lockfile-pins-native-binary"
else
  bad "case30-lockfile-pins-native-binary" "native linux-x64 entry missing or not pinned"
fi
# Install tools runs check-native.sh on both copies.
# shellcheck disable=SC2016 # literal text of the step body
if step_body "Install tools" | grep -qF 'check-native.sh" "$GITHUB_WORKSPACE/tools"' \
  && step_body "Install tools" | grep -qF 'check-native.sh" "$RUNNER_TEMP/deploy-tools"'; then
  ok "case30-install-tools-checks-native"
else
  bad "case30-install-tools-checks-native" "check-native.sh not run on both copies"
fi

## --- Case 31: health-check.sh, check-url.sh -----------------------------------------

HC="$ROOT/scripts/health-check.sh"
# hc NAME WANT_EXIT WANT_OUT URL [VAR=VALUE...]
hc() {
  name=$1 want_exit=$2 want=$3 url=$4
  shift 4
  : >"$WORK/hc-curl.log"
  H_OUT=$(env PATH="$E26/bin:$PATH" CURL_LOG="$WORK/hc-curl.log" CURL_HEADERS="$WORK/hc-h" \
    STUB_HEADERS="$E26/good-headers" "$@" "$HC" "$url" 2>&1)
  H_EXIT=$?
  if [ "$H_EXIT" -eq "$want_exit" ] && [ "$H_OUT" = "$want" ]; then
    ok "case31-$name"
  else
    bad "case31-$name" "exit=$H_EXIT out=[$H_OUT]"
  fi
}
PU="https://example-project.vercel.app"
hc ok 0 "route / 200
route /api/health 200
headers: ok
health: ok" "$PU"
hc api-500 1 "route / 200
route /api/health 500
headers: ok
health: FAIL" "$PU" STUB_CODES="/api/health=500"
hc unreachable 1 "route / 000
route /api/health 000
headers: ok
health: FAIL" "$PU" STUB_CODES="/=junk /api/health="
for h in x-content-type-options x-frame-options strict-transport-security referrer-policy; do
  grep -vi "^$h:" "$E26/good-headers" >"$WORK/hdr-$h"
  hc "missing-$h" 1 "route / 200
route /api/health 200
headers: FAIL $h
health: FAIL" "$PU" STUB_HEADERS="$WORK/hdr-$h"
done
printf 'HTTP/2 200\r\nX-Content-Type-Options: sniff\r\nX-Frame-Options: ALLOWALL\r\nStrict-Transport-Security: max-age=0\r\nReferrer-Policy: no-referrer\r\n\r\n' >"$WORK/hdr-weak"
hc weak-headers 1 "route / 200
route /api/health 200
headers: FAIL x-content-type-options,x-frame-options,strict-transport-security
health: FAIL" "$PU" STUB_HEADERS="$WORK/hdr-weak"
printf 'HTTP/2 200\r\nX-CONTENT-TYPE-OPTIONS: NoSniff\r\nx-frame-options: sameorigin\r\nStrict-Transport-Security: includeSubDomains; max-age=31536000\r\nReferrer-Policy: same-origin\r\n\r\n' >"$WORK/hdr-case"
hc headers-case-insensitive 0 "route / 200
route /api/health 200
headers: ok
health: ok" "$PU" STUB_HEADERS="$WORK/hdr-case"
for u in "" "http://example-project.vercel.app" "https://example-project.vercel.app/" \
  "https://Example.vercel.app" "https://localhost" "https://example.vercel.app:8443" \
  "https://example.vercel.app/?x" "$(printf 'https://example.vercel.app\nx')"; do
  hc "url-refused-[$(printf '%s' "$u" | tr '\n' '~')]" 1 "verify: FAIL production-url-invalid" "$u"
done
if [ ! -s "$WORK/hc-curl.log" ]; then ok "case31-refused-url-not-fetched"; else bad "case31-refused-url-not-fetched" "curl ran"; fi
# Every request is pinned to https.
: >"$WORK/hc-curl.log"
env PATH="$E26/bin:$PATH" CURL_LOG="$WORK/hc-curl.log" CURL_HEADERS="$WORK/hc-h" STUB_HEADERS="$E26/good-headers" \
  "$HC" "$PU" >/dev/null 2>&1
if [ "$(grep -c -- "--proto =https" "$WORK/hc-curl.log")" -eq 3 ]; then
  ok "case31-https-only"
else
  bad "case31-https-only" "curl=[$(cat "$WORK/hc-curl.log")]"
fi

## --- Case 32: incident.sh with a stub gh -------------------------------------------

INC="$ROOT/scripts/incident.sh"
mkdir -p "$WORK/ghbin"
cat >"$WORK/ghbin/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$GH_LOG"
case "$1 $2" in
  "issue list") printf '%s' "${GH_OPEN:-}" ;;
  "issue create"|"issue comment")
    prev=""; for a in "$@"; do [ "$prev" = "--body-file" ] && cp "$a" "$GH_BODY"; prev=$a; done ;;
esac
exit "${GH_EXIT:-0}"
STUB
chmod +x "$WORK/ghbin/gh"
printf 'route / 200\nroute /api/health 500\nheaders: ok\nhealth: FAIL\n' >"$WORK/report.txt"
# inc NAME WANT_OUT GH_OPEN MODE [ARGS...]
inc() {
  name=$1 want=$2 open=$3
  shift 3
  : >"$WORK/gh.log"
  : >"$WORK/gh-body"
  I_OUT=$(env PATH="$WORK/ghbin:$PATH" GH_LOG="$WORK/gh.log" GH_BODY="$WORK/gh-body" GH_OPEN="$open" \
    RUN_URL="https://github.com/acme/controller/actions/runs/1" "$INC" "$@" 2>&1)
  I_EXIT=$?
}
inc open "incident: opened" "" fail "$WORK/report.txt"
if [ "$I_EXIT" -eq 0 ] && [ "$I_OUT" = "incident: opened" ] \
  && grep -q '^issue create --title Production health check failing --label incident --body-file ' "$WORK/gh.log" \
  && grep -q '^label create incident' "$WORK/gh.log" \
  && grep -q 'route /api/health 500' "$WORK/gh-body" \
  && grep -q 'actions/runs/1' "$WORK/gh-body"; then
  ok "case32-fail-opens-issue"
else
  bad "case32-fail-opens-issue" "exit=$I_EXIT out=[$I_OUT] gh=[$(cat "$WORK/gh.log")]"
fi
inc update "incident: updated" "7" fail "$WORK/report.txt"
if [ "$I_EXIT" -eq 0 ] && [ "$I_OUT" = "incident: updated" ] \
  && grep -q '^issue comment 7 --body-file ' "$WORK/gh.log" && ! grep -q '^issue create' "$WORK/gh.log"; then
  ok "case32-fail-comments-on-open-issue"
else
  bad "case32-fail-comments-on-open-issue" "exit=$I_EXIT out=[$I_OUT] gh=[$(cat "$WORK/gh.log")]"
fi
inc close "incident: closed" "$(printf '7\n9')" ok
if [ "$I_EXIT" -eq 0 ] && [ "$I_OUT" = "incident: closed" ] \
  && grep -q '^issue close 7 --comment Recovered' "$WORK/gh.log" \
  && grep -q '^issue close 9 --comment Recovered' "$WORK/gh.log"; then
  ok "case32-ok-closes-open-issues"
else
  bad "case32-ok-closes-open-issues" "exit=$I_EXIT out=[$I_OUT] gh=[$(cat "$WORK/gh.log")]"
fi
inc none "incident: none" "" ok
if [ "$I_EXIT" -eq 0 ] && [ "$I_OUT" = "incident: none" ] && ! grep -q '^issue close\|^issue create\|^issue comment' "$WORK/gh.log"; then
  ok "case32-ok-without-issue-does-nothing"
else
  bad "case32-ok-without-issue-does-nothing" "exit=$I_EXIT out=[$I_OUT]"
fi
inc gh-fails "incident: FAIL" "" fail "$WORK/report.txt"
I1="$I_OUT/$I_EXIT"
: >"$WORK/gh.log"
I_OUT=$(env PATH="$WORK/ghbin:$PATH" GH_LOG="$WORK/gh.log" GH_BODY="$WORK/gh-body" GH_EXIT=1 \
  "$INC" fail "$WORK/report.txt" 2>&1)
I2="$I_OUT/$?"
inc bad-number "incident: FAIL" "7;rm" ok
I3="$I_OUT/$I_EXIT"
inc bad-mode "incident: FAIL" "" reopen
I4="$I_OUT/$I_EXIT"
if [ "$I2" = "incident: FAIL/1" ] && [ "$I3" = "incident: FAIL/1" ] && [ "$I4" = "incident: FAIL/1" ] \
  && [ "$I1" = "incident: opened/0" ]; then
  ok "case32-fails-closed"
else
  bad "case32-fails-closed" "gh-error=[$I2] bad-number=[$I3] bad-mode=[$I4]"
fi

## --- Case 19: real allowlists validate ----------------------------------------------
# Both name the BWI source repository; every entry (possibly none) is well-formed;
# production holds only plain vX.Y.Z tags and staging only vX.Y.Z-rc.N tags.

# allowlist_ok FILE TAG-REGEX
allowlist_ok() {
  jq -e --arg re "$2" '
    (keys == ["releases", "source_repository"])
    and .source_repository == "iwmi-deployments/bwi"
    and (.releases | type) == "object"
    and ([.releases | to_entries[]
          | select((.key | test($re) | not)
                   or ((.value | keys) != ["commit", "tag_object", "tree"])
                   or ([.value[] | test("\\A[0-9a-f]{40}\\z")] | all | not))]
         | length) == 0' "$1" >/dev/null 2>&1
}
PLAIN_RE='\Av[0-9]+\.[0-9]+\.[0-9]+\z'
RC_RE='\Av[0-9]+\.[0-9]+\.[0-9]+-rc\.[0-9]+\z'
STAGING_REAL="$ROOT/releases/staging.json"
if allowlist_ok "$ALLOWLIST_REAL" "$PLAIN_RE"; then
  ok "case19-real-production-allowlist"
else
  bad "case19-real-production-allowlist" "$(cat "$ALLOWLIST_REAL")"
fi
if allowlist_ok "$STAGING_REAL" "$RC_RE"; then
  ok "case19-real-staging-allowlist"
else
  bad "case19-real-staging-allowlist" "$(cat "$STAGING_REAL")"
fi
# The check bites: an rc entry in production, a plain entry in staging, a short hash.
H40=0123456789abcdef0123456789abcdef01234567
jq --arg h "$H40" '.releases["v1.0.0-rc.1"] = {tag_object: $h, commit: $h, tree: $h}' "$ALLOWLIST_REAL" >"$WORK/p-rc.json"
jq --arg h "$H40" '.releases["v1.0.0"] = {tag_object: $h, commit: $h, tree: $h}' "$STAGING_REAL" >"$WORK/s-plain.json"
jq --arg h "$H40" '.releases["v1.0.0"] = {tag_object: $h, commit: "abc", tree: $h}' "$ALLOWLIST_REAL" >"$WORK/p-short.json"
jq --arg h "$H40" '.releases["v1.0.0"] = {tag_object: $h, commit: $h, tree: $h}' "$ALLOWLIST_REAL" >"$WORK/p-good.json"
if ! allowlist_ok "$WORK/p-rc.json" "$PLAIN_RE" && ! allowlist_ok "$WORK/s-plain.json" "$RC_RE" \
  && ! allowlist_ok "$WORK/p-short.json" "$PLAIN_RE" && allowlist_ok "$WORK/p-good.json" "$PLAIN_RE"; then
  ok "case19-allowlist-check-bites"
else
  bad "case19-allowlist-check-bites" "a malformed allowlist was accepted or a good one refused"
fi
for f in "$ALLOWLIST_REAL" "$STAGING_REAL"; do
  if [ "$(jq '.releases | length' "$f")" -eq 0 ]; then
    run_verify "$f" "v1.0.0"
    check_case "case19-empty-$(basename "$f" .json)-allowlist-refuses" "verify: FAIL not-allowlisted" 1
  fi
done

## --- Case 27: workflow structure -------------------------------------------------------
# Promote: secrets appear only in promote-job step env, never in a run: or with:,
# a job- or workflow-level env, or the un-gated preflight job; exactly the five
# expected secrets; the bypass secret only where staging needs it; environment and
# concurrency follow the target; no database stage. Health: no secrets, only
# contents read and issues write, every 30 minutes plus manual dispatch.

# shellcheck disable=SC2016 # ruby program; ${{ }} are literal workflow expressions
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
        v.to_s.scan(/secrets\.([A-Z_]+)/) do |m|
          used << m[0]
          problems << "secret-in-#{jname}" if jname != "promote"
          if m[0] == "VERCEL_AUTOMATION_BYPASS_SECRET" &&
             !["Check deployment configuration", "Verify staging routes"].include?(st["name"])
            problems << "bypass-in-#{st["name"]}"
          end
        end
      end
    end
  end
  problems << "secret-set" if used.uniq.sort != %w[SOURCE_DEPLOY_KEY VERCEL_AUTOMATION_BYPASS_SECRET VERCEL_ORG_ID VERCEL_PROJECT_ID VERCEL_TOKEN]
  inputs = w[true]["workflow_dispatch"]["inputs"] rescue w["on"]["workflow_dispatch"]["inputs"]
  t = inputs["target"]
  problems << "target-input" unless t["type"] == "choice" && t["options"] == %w[production staging] && t["default"] == "production"
  problems << "environment" if w["jobs"]["promote"]["environment"] != "${{ inputs.target }}"
  problems << "concurrency" if w["concurrency"]["group"] != "promote-${{ inputs.target }}"
  problems << "supabase" if File.read(ARGV[0]).downcase.include?("supabase")
  steps = w["jobs"]["promote"]["steps"]
  rb = steps.find { |s| s["name"] == "Roll back production" }
  problems << "rollback-if" unless rb && rb["if"] == "failure() && inputs.target == '"'"'production'"'"' && steps.routes.outcome == '"'"'failure'"'"'"
  names = steps.map { |s| s["name"] }
  order = ["Record previous production", "Build", "Verify tools", "Deploy", "Confirm production alias",
           "Verify production routes", "Roll back production"]
  problems << "step-order" unless order.map { |n| names.index(n) }.each_cons(2).all? { |a, b| a && b && a < b }
  problems << "previous-before-install" unless names.index("Install") < names.index("Record previous production")

  h = YAML.load_file(ARGV[1])
  hon = h[true] || h["on"]
  problems << "health-secrets" if File.read(ARGV[1]).include?("secrets.")
  problems << "health-cron" unless hon["schedule"] == [{ "cron" => "*/30 * * * *" }] && hon.key?("workflow_dispatch")
  problems << "health-permissions" unless h["permissions"] == {} &&
    h["jobs"].values.all? { |j| j["permissions"] == { "contents" => "read", "issues" => "write" } }
  print problems.join(",")' "$WORKFLOW" "$HEALTH_WORKFLOW" 2>&1)
if [ -z "$W27" ]; then
  ok "case27-workflow-structure"
else
  bad "case27-workflow-structure" "problems=[$W27]"
fi

# Health workflow bodies: check retries once, then reports codes only.
mkdir -p "$E26/hbodies"
step_body "Check production" health "$HEALTH_WORKFLOW" >"$E26/hbodies/check.sh"
HWS="$WORK/hws"
mkdir -p "$HWS/scripts" "$WORK/hrt"
cp "$ROOT"/scripts/*.sh "$HWS/scripts/"
: >"$WORK/hc-curl.log"
HB_OUT=$(cd "$HWS" && env PATH="$E26/bin:$PATH" RUNNER_TEMP="$WORK/hrt" CURL_LOG="$WORK/hc-curl.log" \
  CURL_HEADERS="$WORK/hc-h" STUB_HEADERS="$E26/good-headers" STUB_CODES="/api/health=500" \
  HEALTH_RETRY_SECONDS=0 PRODUCTION_URL="$PU" bash --noprofile --norc -eo pipefail "$E26/hbodies/check.sh" 2>&1)
HB_EXIT=$?
if [ "$HB_EXIT" -ne 0 ] && [ "$HB_OUT" = "route / 200
route /api/health 500
headers: ok
health: FAIL" ] && [ "$(grep -c '/api/health' "$WORK/hc-curl.log")" -eq 2 ]; then
  ok "case27-health-check-retries-and-fails"
else
  bad "case27-health-check-retries-and-fails" "exit=$HB_EXIT out=[$HB_OUT]"
fi

## --- Case 33: dependabot ---------------------------------------------------------------

D33=$(ruby -ryaml -e '
  d = YAML.load_file(ARGV[0])
  u = d["updates"].map { |x| [x["package-ecosystem"], x["directory"], x["schedule"]["interval"]] }.sort
  print(d["version"] == 2 && u == [["github-actions", "/", "weekly"], ["npm", "/tools", "weekly"]] ? "ok" : u.inspect)' \
  "$ROOT/.github/dependabot.yml" 2>&1)
if [ "$D33" = "ok" ]; then ok "case33-dependabot"; else bad "case33-dependabot" "$D33"; fi

## --- Summary --------------------------------------------------------------------------

printf '\n%d passed, %d failed\n' "$PASS_COUNT" "$FAIL_COUNT"
if [ "$FAIL_COUNT" -gt 0 ]; then
  exit 1
fi
exit 0
