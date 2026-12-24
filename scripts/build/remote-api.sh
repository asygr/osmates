#!/bin/sh
# Writes the remote API's Swift code from Packages/OSMatesRemoteAPI/openapi.yaml, or checks that the code in the
# repository is what the document gives (ADR-0262). A document that breaks a rule of its own stops both.
# Usage: scripts/build/remote-api.sh write|check
set -eu
mode=${1:-}
case $mode in
write | check) ;;
*)
    echo "usage: $0 write|check" >&2
    exit 64
    ;;
esac

cd "$(dirname "$0")/../.."
package=Packages/OSMatesRemoteAPI
tools=$package/Tools
document=$package/openapi.yaml
output=$(mktemp -d)
trap 'rm -rf "$output"' EXIT

swift build --package-path "$tools" --product contract-check
swift build --package-path "$tools" --product swift-openapi-generator
programs=$(swift build --package-path "$tools" --show-bin-path)

api=$output/Generated
mkdir "$api"
"$programs/contract-check" rules "$document" "$api/OperationRules.swift"
"$programs/contract-check" enumerations "$document" "$api/OpenEnumerations.swift"
"$programs/contract-check" unimplemented "$document" "$api/UnimplementedOperations.swift"
"$programs/swift-openapi-generator" generate "$document" --config "$tools/openapi-generator-config.yaml" \
    --output-directory "$api"

generated=$package/Sources/OSMatesRemoteAPI/Generated
if [ "$mode" = write ]; then
    rm -rf "$generated"
    cp -R "$api" "$generated"
elif ! diff -r "$generated" "$api" >"$output/difference"; then
    head -n 40 "$output/difference"
    echo "The Swift code isn't what $document gives: run make remote-api." >&2
    exit 1
fi
