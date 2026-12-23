#!/bin/sh
# The browser's reader and writer of the screen's messages against the vectors the Swift tests read (ADR-0265). Skipped
# without Node, which CI must have.
set -eu

cd "$(dirname "$0")/../../Packages/OSMatesRemoteAPI/Browser"
if ! command -v node >/dev/null 2>&1; then
    echo "test-screen-wire: skipped, Node.js 22.18 or later is not installed"
    [ -z "${CI:-}" ]
    exit
fi
node --test screen-wire.test.mjs
