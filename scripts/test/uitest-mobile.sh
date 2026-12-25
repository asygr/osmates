#!/usr/bin/env bash
set -euo pipefail

# usage: uitest-mobile.sh [kind…], each iPhone, iPhone Duo, iPad or Apple Watch; without one, all four.
# Runs the iPhone and iPad app's UI tests on an iPhone, an iPhone Duo and an iPad simulator and the Apple Watch app's on
# an Apple Watch, one after the other. It makes them, opens no window and deletes them afterwards. `make
# build-mobile-app` built the apps and the tests, of which it needs only .build/mobile/Build/Products. A test that fails
# runs once more, as CI's Macs sometimes stall for a minute while an app opens; one that then passes is a warning.

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
RESULTS="$ROOT/.build/test-results"
PRODUCTS="$ROOT/.build/mobile/Build/Products"
[[ $# -gt 0 ]] || set -- "iPhone" "iPhone Duo" "iPad" "Apple Watch"
# newest <iPhone|iPhone Duo|iPad|Apple Watch>: a runtime and a device type it has, separated by a space. An iPhone
# Duo's bars stand at the side and its runtime can have no other device, so it counts as a kind of its own.
newest() {
    xcrun simctl list runtimes --json | jq -r --arg kind "$1" '
        [.runtimes[] | select(.isAvailable)] | sort_by(.version | split(".") | map(tonumber)) |
        reverse | [.[] | .identifier as $runtime | .supportedDeviceTypes[] |
            select((if .name == "iPhone Duo" then .name else .productFamily end) == $kind) |
            "\($runtime) \(.identifier)"] | first // empty'
}

device=""
cleanup() {
    [[ -z "$device" ]] || xcrun simctl delete "$device"
}
trap cleanup EXIT

mkdir -p "$RESULTS"
status=0
for kind in "$@"; do
    read -r runtime type <<< "$(newest "$kind")"
    if [[ -z "$runtime" && "$kind" == "iPhone Duo" ]]; then
        echo "note: skipped on an iPhone Duo, whose iOS runtime is not in Xcode > Settings > Components" >&2
        continue
    fi
    [[ -n "$runtime" ]] || {
        echo "error: Xcode has no $kind simulator; add a runtime for one in Settings > Components" >&2
        status=1
        continue
    }
    scheme=OSMatesMobile platform=iOS
    [[ "$kind" != "Apple Watch" ]] || scheme=OSMatesWatch platform=watchOS
    tests=("$PRODUCTS/$scheme"_*.xctestrun)
    [[ ${#tests[@]} -eq 1 && -f "${tests[0]}" ]] || {
        echo "error: $PRODUCTS has to hold one $scheme test run; delete older ones and run make build-mobile-app" >&2
        exit 1
    }
    device="$(xcrun simctl create "OSMates UI tests" "$type" "$runtime")"
    # A new simulator's first start takes minutes on CI, longer than a test's wait for the app.
    xcrun simctl bootstatus "$device" -b
    result="$RESULTS/mobile-${kind// /-}.xcresult"
    rm -rf "$result"
    # Without a relaunch xcodebuild 27 runs no failed test again.
    xcodebuild -xctestrun "${tests[0]}" -destination "platform=$platform Simulator,id=$device" \
        -resultBundlePath "$result" -parallel-testing-enabled NO -collect-test-diagnostics never \
        -retry-tests-on-failure -test-iterations 2 -test-repetition-relaunch-enabled YES \
        -test-timeouts-enabled YES -maximum-test-execution-time-allowance 600 -quiet \
        test-without-building || status=$?
    xcrun xcresulttool get test-results tests --path "$result" | jq -r --arg kind "$kind" '
        .. | objects | select(.nodeType == "Test Case" and .result == "Passed") |
        select(any(.children[]?; .nodeType == "Repetition" and .result == "Failed")) |
        "::warning title=Passed only on its second run::\(.name) on \($kind)"' || true
    xcrun simctl shutdown "$device" 2> /dev/null || true
    xcrun simctl delete "$device"
    device=""
done
exit "$status"
