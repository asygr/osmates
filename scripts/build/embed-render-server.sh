#!/bin/sh
# RenderServer.app: virglrenderer's render server as two programs, the server and its contexts', with the libraries they
# open, signed for App Sandbox (ADR-0254). Xcode's identity signs it; a build that signs nothing, and the tests, do it
# ad hoc.
# Usage: scripts/build/embed-render-server.sh <Frameworks> <RenderServer.app> [bundle identifier]
set -eu

if [ $# -lt 2 ] || [ $# -gt 3 ]; then
    echo "usage: $0 <Frameworks> <RenderServer.app> [bundle identifier]" >&2
    exit 64
fi
frameworks=$1
app=$2
configuration=$(cd "$(dirname "$0")/../.." && pwd)/Configs/RenderServer
identifier=${3:-$(plutil -extract CFBundleIdentifier raw -o - "$configuration/Info.plist")}
identity=-
[ "${CODE_SIGNING_ALLOWED:-NO}" = NO ] || identity=${EXPANDED_CODE_SIGN_IDENTITY:--}

# Library validation, the hardened runtime's, needs a team, which an ad hoc signature has none of. The release's export
# signs again, with a timestamp.
sign() {
    if [ "$identity" = - ]; then
        codesign --force --sign - --timestamp=none "$@"
    else
        codesign --force --sign "$identity" --timestamp=none --options runtime "$@"
    fi
}

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Frameworks" "$app/Contents/Resources"
plutil -replace CFBundleIdentifier -string "$identifier" -o "$app/Contents/Info.plist" "$configuration/Info.plist"
cp "$frameworks/RenderServer/kosmickrisp_icd.json" "$app/Contents/Resources/"
for program in virgl_render_server virgl_render_context; do
    cp "$frameworks/RenderServer/virgl_render_server" "$app/Contents/MacOS/$program"
done
# DXMT is there once `make dxmt` ran; without it the render server runs no Direct3D.
for library in "$frameworks"/libvulkan.xcframework/macos-arm64/libvulkan.1.dylib \
    "$frameworks"/libvulkan_kosmickrisp.xcframework/macos-arm64/libvulkan_kosmickrisp.dylib \
    "$frameworks"/libdxmt-native.xcframework/macos-arm64/libdxmt-native.dylib; do
    if [ ! -e "$library" ] && [ "${library##*/}" = libdxmt-native.dylib ]; then continue; fi
    cp "$library" "$app/Contents/Frameworks/"
    sign "$app/Contents/Frameworks/${library##*/}"
done
sign --identifier "$identifier.Context" --entitlements "$configuration/Context.entitlements" \
    "$app/Contents/MacOS/virgl_render_context"
sign --entitlements "$configuration/Server.entitlements" "$app"
