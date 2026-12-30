#!/bin/sh
# NetworkHelper.app: osmates-net, signed for App Sandbox (ADR-0300). Xcode's identity signs it; a build that signs
# nothing, and the tests, do it ad hoc.
# Usage: scripts/build/embed-network-helper.sh <osmates-net> <NetworkHelper.app> [bundle identifier]
set -eu

if [ $# -lt 2 ] || [ $# -gt 3 ]; then
    echo "usage: $0 <osmates-net> <NetworkHelper.app> [bundle identifier]" >&2
    exit 64
fi
app=$2
configuration=$(cd "$(dirname "$0")/../.." && pwd)/Configs/NetworkHelper
identifier=${3:-$(plutil -extract CFBundleIdentifier raw -o - "$configuration/Info.plist")}

rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
plutil -replace CFBundleIdentifier -string "$identifier" -o "$app/Contents/Info.plist" "$configuration/Info.plist"
cp "$1" "$app/Contents/MacOS/osmates-net"
# The release's export signs again, with a timestamp.
if [ "${CODE_SIGNING_ALLOWED:-NO}" = NO ] || [ "${EXPANDED_CODE_SIGN_IDENTITY:--}" = - ]; then
    codesign --force --sign - --timestamp=none --entitlements "$configuration/NetworkHelper.entitlements" "$app"
else
    codesign --force --sign "$EXPANDED_CODE_SIGN_IDENTITY" --timestamp=none --options runtime \
        --entitlements "$configuration/NetworkHelper.entitlements" "$app"
fi
