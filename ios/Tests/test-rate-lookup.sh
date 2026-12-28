#!/bin/sh
# No network access unless --live is supplied.
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/shizhang-rates.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
swiftc -swift-version 5 -module-cache-path "$work/modules" -parse-as-library \
  Shizhang/Models.swift Shizhang/OnlineRates.swift Tests/RateLookupTests.swift -o "$work/RateLookupTests"
"$work/RateLookupTests" "$@"
