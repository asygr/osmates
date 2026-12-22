#!/usr/bin/env bash
set -euo pipefail

# Usage: copy-mobile-licenses.sh <folder>
# Writes the texts of the iPhone and iPad app's Licenses page: OSMates' own license, and for each component of
# ThirdParty with the usage linkedIntoMobileApp a file named after it with its notices in the manifest's order.

[[ $# -eq 1 ]] || {
    echo "usage: $0 <folder>" >&2
    exit 64
}
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
OUTPUT="$1"

rm -rf "$OUTPUT"
mkdir -p "$OUTPUT"
cp "$ROOT/LICENSE" "$OUTPUT/OSMates.txt"

count=0
for manifest in "$ROOT"/ThirdParty/*/component.json; do
    jq -e '.usage | index("linkedIntoMobileApp")' "$manifest" > /dev/null || continue
    file="$OUTPUT/$(jq -r .name "$manifest").txt"
    {
        jq -r '"\(.copyright)\n\(.homepage)"' "$manifest"
        while IFS= read -r notice; do
            echo
            cat "$(dirname "$manifest")/$notice"
        done < <(jq -r '.notices[]' "$manifest")
    } > "$file"
    count=$((count + 1))
done
[[ "$count" -gt 0 ]] || {
    echo "error: no component has the usage linkedIntoMobileApp" >&2
    exit 1
}
