#!/usr/bin/env bash
set -euo pipefail

# Usage: dmg.sh prepare
#        dmg.sh make <app> <image.dmg>
# Lays out the disk image a release signs and notarizes: the app and a link to Applications at the places
# dmg/background.png shows them, with the app's icon for the volume's (ADR-0213). It neither signs nor verifies the
# image; release.sh does. prepare installs dmgbuild at the versions dmg/requirements.txt pins
# into .build/dmgbuild.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/build/python-venv.sh
source "$ROOT/scripts/build/python-venv.sh"
LAYOUT="$ROOT/scripts/release/dmg"
REQUIREMENTS="$LAYOUT/requirements.txt"
VENV="$ROOT/.build/dmgbuild"
VOLUME=OSMates

die() {
    echo "error: $*" >&2
    exit 1
}

prepare() {
    pinned_venv "$VENV" "$REQUIREMENTS" || die "no dmgbuild from $REQUIREMENTS"
    "$VENV/bin/python" -I -m dmgbuild --version >/dev/null || die "dmgbuild does not start"
}

make_image() {
    local app="$1" image="$2"
    [[ -f "$app/Contents/Info.plist" && "$(basename "$app")" == OSMates.app ]] || die "$app is not an OSMates.app"
    [[ "$image" == *.dmg ]] || die "$image does not end in .dmg"
    prepare
    mkdir -p "$(dirname "$image")"
    # dmgbuild warns of the license setting's deprecation whenever it reads settings, which set no license.
    "$VENV/bin/python" -I -W "ignore:Apple has deprecated:FutureWarning" -m dmgbuild \
        -s "$LAYOUT/settings.py" -D app="$(cd "$app" && pwd)" -D background="$LAYOUT/background.png" \
        "$VOLUME" "$image"
}

case "${1:-}" in
prepare)
    [[ $# -eq 1 ]] || die "usage: $0 prepare"
    prepare
    ;;
make)
    [[ $# -eq 3 ]] || die "usage: $0 make <app> <image.dmg>"
    make_image "$2" "$3"
    ;;
*)
    echo "usage: $0 prepare | make <app> <image.dmg>" >&2
    exit 64
    ;;
esac
