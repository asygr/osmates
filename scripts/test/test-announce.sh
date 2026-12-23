#!/usr/bin/env bash
set -euo pipefail

# Nothing is posted: --print, or scripts/test/fakes/curl in place of curl.

SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
export PATH="$SCRIPTS/fakes:$PATH" FAKE_CURL_FOLDER="$WORK"
unset DISCORD_RELEASES_WEBHOOK
WEBHOOK=https://discord.com/api/webhooks/1234567890/secret-token_ABC
TAG=v0.2.0-beta.1
failures=0

fail() {
    echo "FAIL: $*"
    failures=$((failures + 1))
}

announce() {
    "$SCRIPTS/../release/announce.sh" "$@"
}

printed="$(announce --print "$TAG")"
[[ "$(jq -r .content <<<"$printed")" == "OSMates 0.2.0 is out: https://github.com/osmates/osmates/releases/tag/$TAG" ]] ||
    fail "the post says $printed"
[[ "$(jq -c .allowed_mentions <<<"$printed")" == '{"parse":[]}' ]] || fail "it may mention someone: $printed"

output="$(announce "$TAG")" || fail "announce without a webhook failed: $output"
[[ "$output" == *"DISCORD_RELEASES_WEBHOOK is unset"* ]] || fail "the skip says $output"
[[ ! -f "$WORK/arguments" ]] || fail "curl ran without a webhook"

output="$(DISCORD_RELEASES_WEBHOOK="$WEBHOOK" announce "$TAG")" || fail "the post failed: $output"
[[ "$(cat "$WORK/url")" == "$WEBHOOK?wait=true" ]] || fail "curl got $(cat "$WORK/url")"
if grep -q secret-token "$WORK/arguments"; then fail "the webhook is on curl's command line"; fi
grep -qx "Content-Type: application/json" "$WORK/headers" || fail "the body is not sent as JSON"
[[ "$(jq -S . "$WORK/body")" == "$(jq -S . <<<"$printed")" ]] || fail "the body is not the printed message"

# refuses <part of the error> <announce's arguments...>, with the variables already set.
refuses() {
    local reason="$1" output
    shift
    if output="$(announce "$@" 2>&1)"; then
        fail "announce $* was taken"
    elif [[ "$output" != *"$reason"* ]]; then
        fail "announce $* was refused for another reason: $output"
    elif [[ "$output" == *secret-token* ]]; then
        fail "announce $* shows the webhook: $output"
    fi
}

FAKE_CURL_EXIT=22 FAKE_CURL_ANSWER='{"message": "Unknown Webhook"}' DISCORD_RELEASES_WEBHOOK="$WEBHOOK" \
    refuses 'Discord did not take the post: curl exited 22: {"message": "Unknown Webhook"' "$TAG"
DISCORD_RELEASES_WEBHOOK=https://example.com/api/webhooks/1/x refuses "is not the URL of a Discord webhook" "$TAG"
refuses "is not a release's tag" --print 0.2.0
refuses "usage" --print

if [[ $failures -gt 0 ]]; then
    exit 1
fi
echo "announce.sh: all cases passed."
