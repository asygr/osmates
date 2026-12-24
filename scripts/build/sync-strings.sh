#!/usr/bin/env bash
set -euo pipefail

# Usage: sync-strings.sh <derived data> [configuration]
#        sync-strings.sh <derived data> <configuration>-iphonesimulator|<configuration>-watchsimulator
# Brings each String Catalog in step with the strings its target's last build extracted, as an Xcode IDE build does and
# a command-line build does not: keys new in code are added, keys gone from code are marked stale or, with no
# translation, removed. `make build` runs it after xcodebuild for the Mac app's, and `make build-mobile-app` for those of
# the iPhone, iPad and Apple Watch apps.

[[ $# -ge 1 && $# -le 2 ]] || {
    echo "usage: $0 <derived data> [configuration]" >&2
    exit 64
}
INTERMEDIATES="$1/Build/Intermediates.noindex"
CONFIGURATION="${2:-Debug}"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"

# A target's catalogs, then the targets whose strings they hold, each in its project's build folder. Xcode builds a
# package's target in <target>-t.build. OSMatesDomain's sentences are translated in OSMatesInterface's catalog (ADR-0275).
# The App Intents metadata's strings name their table: parameter summaries go to Localizable, phrases to AppShortcuts.
if [[ "$CONFIGURATION" == *-iphonesimulator ]]; then
    CATALOGS=(
        "OSMatesMobile/Localizable.xcstrings" "OSMates.build/OSMatesMobile"
        "OSMatesMobileNotifications/Localizable.xcstrings" "OSMates.build/OSMatesMobileNotifications"
        "OSMatesMobileWidgets/Localizable.xcstrings" "OSMates.build/OSMatesMobileWidgets"
    )
elif [[ "$CONFIGURATION" == *-watchsimulator ]]; then
    CATALOGS=(
        "OSMatesWatch/Localizable.xcstrings" "OSMates.build/OSMatesWatch"
        "OSMatesWatchWidgets/Localizable.xcstrings" "OSMates.build/OSMatesWatchWidgets"
    )
else
    CATALOGS=(
        "OSMates/Localizable.xcstrings OSMates/AppShortcuts.xcstrings" "OSMates.build/OSMates"
        "OSMatesWorker/Localizable.xcstrings" "OSMates.build/OSMatesWorker"
        "OSMatesAppLauncher/Localizable.xcstrings" "OSMates.build/OSMatesAppLauncher"
        "Packages/OSMatesKit/Sources/OSMatesInterface/Resources/Localizable.xcstrings"
        "OSMatesKit.build/OSMatesInterface OSMatesCore.build/OSMatesDomain"
    )
fi

for ((i = 0; i < ${#CATALOGS[@]}; i += 2)); do
    catalogs=()
    for catalog in ${CATALOGS[i]}; do
        catalogs+=("$ROOT/$catalog")
    done
    arguments=()
    for source in ${CATALOGS[i + 1]}; do
        target="${source#*/}"
        builds="$INTERMEDIATES/${source%%/*}/$CONFIGURATION"
        found=${#arguments[@]}
        while IFS= read -r -d '' file; do
            arguments+=(--stringsdata "$file")
        done < <(find "$builds/$target.build" "$builds/$target-t.build" -path '*/Objects-normal/*' \
            -name '*.stringsdata' -print0 2>/dev/null)
        if [[ ${#arguments[@]} -eq $found ]]; then
            echo "error: no strings extracted for $target in $builds; build $CONFIGURATION first" >&2
            exit 1
        fi
        # Without the metadata's strings, sync would drop the target's Shortcuts phrases and parameter summaries.
        if grep -rqE --include='*.swift' '^import AppIntents$' "$ROOT/$target" 2>/dev/null; then
            intents="$(find "$builds/$target.build" -path '*/Objects-normal/*' \
                -name ExtractedAppShortcutsMetadata.stringsdata -print -quit 2>/dev/null)"
            if [[ -z "$intents" ]] || ! jq -e '.tables | length > 0' "$intents" > /dev/null; then
                echo "error: no App Intents metadata extracted for $target in $builds; build it again" >&2
                exit 1
            fi
        fi
    done
    xcrun xcstringstool sync "${catalogs[@]}" "${arguments[@]}"
done
