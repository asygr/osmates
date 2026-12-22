#!/bin/sh
# Fails on a change to the remote API's document that breaks an app or a Mac of the older one (docs/remote-protocol.md,
# Versions): oasdiff reads paths, fields and types, also of events and signed tokens, to which contract-check gives
# paths; contract-check reads the document's own extensions.
# Usage: scripts/check/check-breaking.sh <old openapi.yaml> [<new openapi.yaml>]
# An old document that isn't there passes with a notice: the last release has none.
set -eu
[ $# -ge 1 ] && [ $# -le 2 ] || {
    echo "usage: $0 <old openapi.yaml> [<new openapi.yaml>]" >&2
    exit 64
}
root=$(cd "$(dirname "$0")/../.." && pwd)
package=$root/Packages/OSMatesRemoteAPI
old=$1
new=${2:-$package/openapi.yaml}
if [ ! -f "$old" ]; then
    echo "::notice title=Remote API::the last release has no document to compare with"
    exit 0
fi

"$root/scripts/check/fetch-oasdiff.sh" "$root/.build/oasdiff"
swift build --package-path "$package/Tools" --product contract-check >&2
check=$(swift build --package-path "$package/Tools" --show-bin-path)/contract-check
output=$(mktemp -d)
trap 'rm -rf "$output"' EXIT
"$check" comparable "$old" "$output/old.json"
"$check" comparable "$new" "$output/new.json"
failed=0
"$root/.build/oasdiff/oasdiff" breaking "$output/old.json" "$output/new.json" \
    --severity-levels "$package/Tools/oasdiff-levels.txt" --fail-on WARN --format singleline --color never || failed=1
"$check" compare "$old" "$new" || failed=1
exit "$failed"
