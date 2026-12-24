#!/bin/sh
# The browser page's scripts, among them its reader and writer of the screen's messages against the vectors the Swift
# tests read (ADR-0265, ADR-0278). Skipped without Node, which CI must have.
set -eu

cd "$(dirname "$0")/../../Packages/OSMatesRemoteAPI/Browser/Tests"
if ! command -v node >/dev/null 2>&1; then
    echo "test-browser-page: skipped, Node.js 22.18 or later is not installed"
    [ -z "${CI:-}" ]
    exit
fi
node --test ./*.test.mjs
