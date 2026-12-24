#!/usr/bin/env bash
set -euo pipefail

# Runs the iPhone and iPad app's UI tests on an iPhone, an iPhone Duo and an iPad simulator and the Apple Watch app's on
# an Apple Watch, one after the other. It makes them, opens no window and deletes them afterwards. `make
# build-mobile-app` built the apps and the tests.

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
RESULTS="$ROOT/.build/test-results"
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
for kind in "iPhone" "iPhone Duo" "iPad" "Apple Watch"; do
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
    device="$(xcrun simctl create "OSMates UI tests" "$type" "$runtime")"
    # A new simulator's first start takes minutes on CI, longer than a test's wait for the app.
    xcrun simctl bootstatus "$device" -b
    rm -rf "$RESULTS/mobile-${kind// /-}.xcresult"
    xcodebuild -project "$ROOT/OSMates.xcodeproj" -scheme "$scheme" -derivedDataPath "$ROOT/.build/mobile" \
        -onlyUsePackageVersionsFromResolvedFile -destination "platform=$platform Simulator,id=$device" \
        -resultBundlePath "$RESULTS/mobile-${kind// /-}.xcresult" -parallel-testing-enabled NO \
        -test-timeouts-enabled YES -maximum-test-execution-time-allowance 600 -quiet \
        -skipPackagePluginValidation CODE_SIGNING_ALLOWED=NO test-without-building || status=$?
    xcrun simctl shutdown "$device" 2> /dev/null || true
    xcrun simctl delete "$device"
    device=""
done
exit "$status"
