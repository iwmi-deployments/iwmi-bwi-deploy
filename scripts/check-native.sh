#!/usr/bin/env bash
#
# check-native.sh DIR
#
# The vercel launcher (dist/vc.js) runs the native binary from
# @vercel/vc-native-<platform>; only when that package is missing does it
# download one at run time (dist/native-download.js) into the CLI cache,
# outside every digested directory. This refuses that case: DIR/node_modules
# must hold vercel and @vercel/vc-native-linux-x64 at the same version, and
# the binary must be a regular executable file. Prints exactly "native: ok",
# or "verify: FAIL tool-integrity" and exits 1.

fail() {
  printf 'verify: FAIL tool-integrity\n'
  exit 1
}

[ "$#" -eq 1 ] || fail
NM="$1/node_modules"
CLI=$(jq -r '.version // empty' "$NM/vercel/package.json" 2>/dev/null) || fail
NATIVE=$(jq -r '.version // empty' "$NM/@vercel/vc-native-linux-x64/package.json" 2>/dev/null) || fail
BIN="$NM/@vercel/vc-native-linux-x64/bin/vercel"
[ -n "$CLI" ] && [ "$CLI" = "$NATIVE" ] || fail
[ -f "$BIN" ] && ! [ -L "$BIN" ] && [ -x "$BIN" ] || fail

printf 'native: ok\n'
exit 0
