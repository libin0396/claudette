#!/bin/sh
# Usage: sh desktop/test-swift.sh
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
"${SWIFTC:-swiftc}" -swift-version 5 -module-cache-path "$tmp/cache" \
    "$here/SessionProtocol.swift" "$here/ChildProcess.swift" "$here/SmokeTests.swift" -o "$tmp/smoke"
"$tmp/smoke"
