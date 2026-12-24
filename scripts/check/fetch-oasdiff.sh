#!/bin/sh
# Fetches oasdiff, which compares two OpenAPI documents (ADR-0262).
# Usage: scripts/check/fetch-oasdiff.sh <folder>
set -eu
VERSION=1.46.0
# The digest GitHub lists for the release asset, universal for both Mac architectures.
SHA256=a3e21a4d715f4b53ab2cef7cc5c8ec3da5916eefb60c318bf34a829ec0ab05ec
output=$1
[ "$(cat "$output/.version" 2>/dev/null)" = "$VERSION" ] && exit 0
archive="$output.download/oasdiff_${VERSION}_darwin_all.tar.gz"
mkdir -p "$output.download"
if ! echo "$SHA256  $archive" | shasum -a 256 -c -s 2>/dev/null; then
    curl --fail --silent --show-error --location --output "$archive" \
        "https://github.com/oasdiff/oasdiff/releases/download/v$VERSION/$(basename "$archive")"
    echo "$SHA256  $archive" | shasum -a 256 -c -s
fi
rm -rf "$output"
mkdir -p "$output"
tar -xzf "$archive" -C "$output"
echo "$VERSION" >"$output/.version"
