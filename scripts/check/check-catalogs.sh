#!/usr/bin/env bash
set -euo pipefail

# Usage: check-catalogs.sh [<sources> <catalog>]
# Fails when code uses a key its String Catalog lacks, or a text takes other arguments than its key, for every catalog of
# the project or for the one given. A catalog can have more than one folder of sources, separated by spaces.

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
INTERFACE=Packages/OSMatesKit/Sources/OSMatesInterface
CATALOGS=(
    OSMates OSMates/Localizable.xcstrings
    OSMatesWorker OSMatesWorker/Localizable.xcstrings
    OSMatesAppLauncher OSMatesAppLauncher/Localizable.xcstrings
    "OSMatesMobile OSMatesMobileShared" OSMatesMobile/Localizable.xcstrings
    "OSMatesMobileNotifications OSMatesMobileShared/QuestionNoticeWords.swift" OSMatesMobileNotifications/Localizable.xcstrings
    "OSMatesMobileWidgets OSMatesMobileGlances" OSMatesMobileWidgets/Localizable.xcstrings
    "OSMatesWatch OSMatesMobileShared" OSMatesWatch/Localizable.xcstrings
    "OSMatesWatchWidgets OSMatesMobileGlances" OSMatesWatchWidgets/Localizable.xcstrings
    "$INTERFACE" "$INTERFACE/Resources/Localizable.xcstrings"
)

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# By Xcode's own lightweight extraction, which writes an interpolation of a type it can't tell as %arg: catalog-keys.py
# takes that for any format specifier the build writes.
missing_keys() {
    local catalog="$2" extracted missing sources
    read -ra sources <<< "$1"
    extracted="$(mktemp -d "$WORK/extracted.XXXXXX")"
    if ! find "${sources[@]}" -name '*.swift' -print0 |
        xargs -0 xcrun xcstringstool extract --modern-localizable-strings --SwiftUI --output-format xcstrings \
            --output-directory "$extracted" > /dev/null; then
        echo "error: no strings extracted from $1" >&2
        return 1
    fi
    if [[ ! -e "$extracted/Localizable.xcstrings" ]]; then return 0; fi
    if ! missing="$(python3 -I "$ROOT/scripts/check/catalog-keys.py" "$extracted/Localizable.xcstrings" \
        "$catalog")"; then
        echo "error: $catalog lacks keys its code uses; make build syncs it:" >&2
        printf '%s\n' "$missing" | sed 's/^/  /' >&2
        return 1
    fi
}

# By such a text a translation shows another argument, or crashes.
other_formats() {
    local wrong
    if ! wrong="$(python3 -I "$ROOT/scripts/check/catalog-formats.py" "$@")"; then
        echo "error: a String Catalog's text takes other arguments than its key:" >&2
        printf '%s\n' "$wrong" | sed 's/^/  /' >&2
        return 1
    fi
}

texts=()
case $# in
0)
    cd "$ROOT"
    while IFS= read -r -d '' catalog; do
        texts+=("$catalog")
    done < <(find OSMates OSMatesWorker OSMatesAppLauncher OSMatesMobile OSMatesMobileNotifications \
        OSMatesMobileWidgets OSMatesWatch OSMatesWatchWidgets "$INTERFACE" -name '*.xcstrings' -print0)
    ;;
2)
    CATALOGS=("$1" "$2")
    texts=("$2")
    ;;
*)
    echo "usage: $0 [<sources> <catalog>]" >&2
    exit 64
    ;;
esac

status=0
for ((i = 0; i < ${#CATALOGS[@]}; i += 2)); do
    missing_keys "${CATALOGS[i]}" "${CATALOGS[i + 1]}" || status=1
done
other_formats "${texts[@]}" || status=1
exit $status
