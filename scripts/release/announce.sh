#!/usr/bin/env bash
set -euo pipefail

# Usage: announce.sh [--print] <tag>
# Posts the tag's version and a link to its GitHub release to #osmates-releases. Skips without
# DISCORD_RELEASES_WEBHOOK, whose URL never reaches a command line or the log (ADR-0270).

die() {
    echo "error: $*" >&2
    exit 1
}

# shellcheck source=scripts/release/github.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/github.sh"

message() {
    jq -n --arg content "OSMates $VERSION is out: $RELEASES/tag/$TAG" \
        '{username: "OSMates", content: $content, allowed_mentions: {parse: []}}'
}

# The URL goes to curl in a config it reads from a pipe; wait=true makes Discord answer a refusal with its reason.
post() {
    local answer status=0
    [[ "$DISCORD_RELEASES_WEBHOOK" =~ ^https://(discord|discordapp)\.com/api/webhooks/[0-9]+/[A-Za-z0-9_-]+$ ]] ||
        die "DISCORD_RELEASES_WEBHOOK is not the URL of a Discord webhook"
    answer="$(curl --config <(printf 'url = "%s?wait=true"\n' "$DISCORD_RELEASES_WEBHOOK") --silent --show-error \
        --fail-with-body --retry 3 --max-time 60 --header "Content-Type: application/json" --data-binary @- \
        <<<"$1" 2>&1)" || status=$?
    [[ $status -eq 0 ]] || die "Discord did not take the post: curl exited $status: $answer"
}

main() {
    local print=false payload
    if [[ "${1:-}" == --print ]]; then
        print=true
        shift
    fi
    [[ $# -eq 1 ]] || {
        echo "usage: $0 [--print] <tag>" >&2
        exit 64
    }
    TAG="$1"
    parse_tag "$TAG"
    if [[ "$print" == false && -z "${DISCORD_RELEASES_WEBHOOK:-}" ]]; then
        echo "DISCORD_RELEASES_WEBHOOK is unset: OSMates $VERSION is not posted to #osmates-releases."
        return 0
    fi
    payload="$(message)"
    if [[ "$print" == true ]]; then
        echo "$payload"
        return 0
    fi
    post "$payload"
    echo "Posted OSMates $VERSION to #osmates-releases."
}

main "$@"
