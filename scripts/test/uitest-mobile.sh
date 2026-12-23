#!/usr/bin/env bash
set -euo pipefail

# Runs the iPhone and iPad app's UI tests on an iPhone and an iPad simulator, one after the other. It makes both, opens
# no window and deletes them afterwards. `make build-mobile-app` built the app and the tests.

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
RESULTS="$ROOT/.build/test-results"
# newest <iPhone|iPad>: a runtime and a device type it has, separated by a space. A runtime can be for one device only,
# as iOS 27.1 is for the iPhone Duo.
newest() {
    xcrun simctl list runtimes --json | jq -r --arg family "$1" '
        [.runtimes[] | select(.platform == "iOS" and .isAvailable)] | sort_by(.version | split(".") | map(tonumber)) |
        reverse | [.[] | .identifier as $runtime | .supportedDeviceTypes[] | select(.productFamily == $family) |
            "\($runtime) \(.identifier)"] | first // empty'
}

device=""
cleanup() {
    [[ -z "$device" ]] || xcrun simctl delete "$device"
}
trap cleanup EXIT

mkdir -p "$RESULTS"
status=0
for family in iPhone iPad; do
    read -r runtime type <<< "$(newest "$family")"
    [[ -n "$runtime" ]] || {
        echo "error: Xcode has no $family simulator; add an iOS runtime for one in Settings > Components" >&2
        status=1
        continue
    }
    device="$(xcrun simctl create "OSMates UI tests" "$type" "$runtime")"
    # A new simulator's first start takes minutes on CI, longer than a test's wait for the app.
    xcrun simctl bootstatus "$device" -b
    rm -rf "$RESULTS/mobile-$family.xcresult"
    xcodebuild -project "$ROOT/OSMates.xcodeproj" -scheme OSMatesMobile -derivedDataPath "$ROOT/.build/mobile" \
        -onlyUsePackageVersionsFromResolvedFile -destination "platform=iOS Simulator,id=$device" \
        -resultBundlePath "$RESULTS/mobile-$family.xcresult" -parallel-testing-enabled NO \
        -test-timeouts-enabled YES -maximum-test-execution-time-allowance 600 -quiet \
        CODE_SIGNING_ALLOWED=NO test-without-building || status=$?
    xcrun simctl shutdown "$device" 2> /dev/null || true
    xcrun simctl delete "$device"
    device=""
done
exit "$status"
