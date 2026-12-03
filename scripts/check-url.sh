#!/usr/bin/env bash
#
# check-url.sh URL
#
# Accepts only an origin of the form https://host.name: lowercase, at least one
# dot, no port, path, query, trailing slash or whitespace. Prints exactly
# "url: ok", or "verify: FAIL production-url-invalid" and exits 1. An unset or
# empty URL fails.

URL_RE='^https://[a-z0-9-]+(\.[a-z0-9-]+)+$'
if [ "$#" -ne 1 ] || ! [[ "$1" =~ $URL_RE ]]; then
  printf 'verify: FAIL production-url-invalid\n'
  exit 1
fi
printf 'url: ok\n'
exit 0
