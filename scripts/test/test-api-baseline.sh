#!/usr/bin/env bash
set -euo pipefail

# Which release api-baseline.sh compares with, against a git that has the tags of FAKE_TAGS and writes nothing: the
# reference takes the last stable one, the remote API's document the last of either kind (ADR-0130, ADR-0262).

SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
failures=0

mkdir "$WORK/bin"
cat >"$WORK/bin/git" <<'GIT'
#!/usr/bin/env bash
set -euo pipefail
case "$1" in
ls-remote) for tag in $FAKE_TAGS; do printf '0\trefs/tags/%s\n' "$tag"; done ;;
rev-parse) echo false ;;
fetch) ;;
cat-file) [[ " $FAKE_DOCUMENTS " == *" ${3%%:*} "* ]] ;;
archive)
    folder="$(mktemp -d)"
    trap 'rm -rf "$folder"' EXIT
    for path in "${@:3}"; do
        mkdir -p "$folder/$(dirname "$path")"
        echo "$2" >"$folder/$path"
    done
    tar -c -C "$folder" "${@:3}"
    ;;
*) exit 1 ;;
esac
GIT
chmod +x "$WORK/bin/git"

# expect <kind> <tag, or nothing> <file it unpacks> <tags> <those with the document>
expect() {
    local folder="$WORK/out" found=""
    FAKE_TAGS="$4" FAKE_DOCUMENTS="$5" PATH="$WORK/bin:$PATH" "$SCRIPTS/../check/api-baseline.sh" "$1" "$folder" \
        >/dev/null
    if [[ -f "$folder/$3" ]]; then found="$(<"$folder/$3")"; fi
    if [[ "$found" != "$2" || "$(cat "$folder/tag" 2>/dev/null || true)" != "$2" ]]; then
        echo "FAIL: $1 among $4 took '$found', not '$2'"
        failures=$((failures + 1))
    fi
}

reference() { expect reference "$1" Configs/Shared.xcconfig "$2" ""; }
document() { expect remote-api "$1" Packages/OSMatesRemoteAPI/openapi.yaml "$2" "${3-$2}"; }

reference "" ""
reference v0.9.0-beta.10 "v0.9.0-beta.2 v0.9.0-beta.10 v0.8.0-beta.1 v1-old"
reference v1.0.0 "v0.9.0 v1.0.0 v1.0.0-beta.3 v1.1.0-beta.1"
document "" ""
document v0.9.0-beta.10 "v0.9.0-beta.2 v0.9.0-beta.10 v0.8.0-beta.1 v1-old"
document v1.1.0-beta.1 "v0.9.0 v1.0.0 v1.0.0-beta.3 v1.1.0-beta.1"
document v1.1.0 "v1.0.0 v1.1.0-beta.1 v1.1.0"
document "" "v0.8.0-beta.1 v0.9.0-beta.1" "v0.8.0-beta.1"
if "$SCRIPTS/../check/api-baseline.sh" "$WORK/out" 2>/dev/null; then
    echo "FAIL: api-baseline.sh took a folder without a kind"
    failures=$((failures + 1))
fi

if [[ $failures -gt 0 ]]; then
    exit 1
fi
echo "api-baseline.sh: all cases passed."
