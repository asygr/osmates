#!/usr/bin/env bash
set -euo pipefail

# Usage: cloudkit.sh develop   validates Configs/OSMates.ckdb and imports it into the container's Development
#        cloudkit.sh check     fails unless Production has every record type, field and index of Configs/OSMates.ckdb
# Between the two a person presses Deploy Schema Changes in CloudKit Console: Apple has no command for it (ADR-0281).
# CLOUDKIT_MANAGEMENT_TOKEN holds the token, which keeps it out of the keychain and the arguments.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCHEMA="$ROOT/Configs/OSMates.ckdb"
CONTAINER=(--team-id D7HJ5TFYCU --container-id iCloud.com.osmates.OSMates)

# One line for each type and field, such as "Question.sealed ENCRYPTED BYTES": an export has another order, more fields
# and grants.
flat() {
    awk '
        /^[[:space:]]*RECORD TYPE/ { type = $3; gsub(/"/, "", type); print type; next }
        /^[[:space:]]*\)/ { type = ""; next }
        type != "" && NF > 1 && $1 != "GRANT" {
            field = $1; gsub(/"/, "", field); sub(/,[[:space:]]*$/, ""); $1 = ""; print type "." field $0
        }' | LC_ALL=C sort
}

develop() {
    xcrun cktool validate-schema "${CONTAINER[@]}" --environment development --file "$SCHEMA"
    xcrun cktool import-schema "${CONTAINER[@]}" --environment development --validate --file "$SCHEMA"
}

check() {
    local deployed lacking
    deployed="$(xcrun cktool export-schema "${CONTAINER[@]}" --environment production)"
    lacking="$(LC_ALL=C comm -23 <(flat <"$SCHEMA") <(flat <<<"$deployed"))"
    if [[ -n "$lacking" ]]; then
        printf 'error: Production lacks:\n%s\n' "$lacking" >&2
        exit 1
    fi
    echo "Production has every type, field and index of Configs/OSMates.ckdb. An export doesn't name subscriptions."
}

case "${1:-}" in
develop | check)
    [[ -n "${CLOUDKIT_MANAGEMENT_TOKEN:-}" ]] || {
        echo "error: set CLOUDKIT_MANAGEMENT_TOKEN to a management token of CloudKit Console" >&2
        exit 1
    }
    "$1"
    ;;
*)
    echo "usage: $0 develop | check" >&2
    exit 64
    ;;
esac
