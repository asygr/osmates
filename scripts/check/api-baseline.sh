#!/usr/bin/env bash
set -euo pipefail

# Usage: api-baseline.sh reference|remote-api <folder>
# Unpacks what the last release promised into <folder>, and its tag into <folder>/tag:
# - reference: docs/reference and Configs/Shared.xcconfig at the highest stable tag v<x.y.z>, or before any the highest
#   beta, whose comparison only prints notices (ADR-0130).
# - remote-api: the remote API's document at the highest tag of either kind, since an app updates apart from the Mac
#   (ADR-0262).
# Without a release, or without the document in it, the folder stays empty, which APIBaselineTests and check-breaking.sh
# read as nothing to compare.

usage() {
    echo "usage: $0 reference|remote-api <folder>" >&2
    exit 64
}
[[ $# -eq 2 ]] || usage
case "$1" in
reference) PATHS=(docs/reference Configs/Shared.xcconfig) ;;
remote-api) PATHS=(Packages/OSMatesRemoteAPI/openapi.yaml) ;;
*) usage ;;
esac
KIND="$1"
FOLDER="$2"
rm -rf "$FOLDER"
mkdir -p "$FOLDER"

# A runner's network can fail a name lookup for a while: each fetch gets three tries, 10 and then 20 s apart.
with_retries() {
    local attempt=1
    until "$@"; do
        ((attempt < 3)) || return 1
        echo "$1 $2 failed; trying again in $((attempt * 10)) s" >&2
        sleep $((attempt * 10))
        attempt=$((attempt + 1))
    done
}

# A failed ls-remote stops here rather than reading as no release.
REFS="$(with_retries git ls-remote --tags --refs origin 'v*')"
TAGS="$(sed 's|.*refs/tags/||' <<<"$REFS" | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+(-beta\.[0-9]+)?$' || true)"
# sort -V puts a beta after its release, so the stable tag of the same version goes first here.
STABLE="$({ grep -v -- '-beta\.' || true; } <<<"$TAGS" | sort -V | tail -n 1)"
TAG="$(sort -V <<<"$TAGS" | tail -n 1)"
if [[ -n "$STABLE" && ("$KIND" == reference || "$TAG" == "$STABLE"-beta.*) ]]; then TAG="$STABLE"; fi
if [[ -z "$TAG" ]]; then
    echo "::notice title=API::no release to compare with"
    exit 0
fi

# --depth on a full clone would make it, and every worktree that shares its .git, shallow.
if [[ "$(git rev-parse --is-shallow-repository)" == true ]]; then
    with_retries git fetch --quiet --no-tags --depth=1 origin "refs/tags/$TAG:refs/tags/$TAG"
else
    with_retries git fetch --quiet --no-tags origin "refs/tags/$TAG:refs/tags/$TAG"
fi
if [[ "$KIND" == remote-api ]] && ! git cat-file -e "$TAG:${PATHS[0]}" 2>/dev/null; then
    echo "$TAG has no remote API document."
    exit 0
fi
git archive "$TAG" "${PATHS[@]}" | tar -x -C "$FOLDER"
echo "$TAG" >"$FOLDER/tag"
echo "The $KIND is compared with $TAG."
