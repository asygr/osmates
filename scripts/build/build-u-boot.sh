#!/usr/bin/env bash
set -euo pipefail

# Usage: build-u-boot.sh <folder>
# Writes u-boot.bin, the firmware an Android machine starts from, and its license, u-boot-COPYING.txt: U-Boot for
# QEMU's arm64 machine with the configuration Google builds for its virtual devices. ThirdParty/u-boot pins the source.
# llvm-mingw's clang and lld build it, and Xcode's clang the tools that run here. The same pins give the same bytes,
# and a build of the same inputs is skipped.

if [[ $# -ne 1 ]]; then
    echo "usage: $0 <folder>" >&2
    exit 64
fi
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
mkdir -p "$1"
OUTPUT="$(cd "$1" && pwd)"
WORK="$ROOT/.build/u-boot"
BUILT="$WORK/u-boot.bin"
# macOS has GNU make 3.81, and U-Boot's Makefile needs 3.82. It puts nothing into the firmware.
# GNU's own server is slow at times and then ends a download early, so its mirrors come first.
MAKE_URLS=(https://ftpmirror.gnu.org/gnu/make/make-4.4.1.tar.gz https://ftp.gnu.org/gnu/make/make-4.4.1.tar.gz)
MAKE_SHA256="dd16fb1d67bfab79a72f5e8390735c49e3e8e70b4945a15ab1f81ddb78658fb3"
CONFIGURATION=(configs/qemu_arm64_defconfig qemu-minimal.fragment arm.fragment cuttlefish.fragment)

manifest() {
    plutil -extract "$1" raw -o - "$ROOT/ThirdParty/u-boot/component.json"
}
COMMIT="$(manifest version)"
SOURCE_SHA256="$(manifest source.sha256)"

"$ROOT/scripts/build/fetch-llvm-mingw.sh" "$ROOT/.build/llvm-mingw"
STAMP="$(cat "${BASH_SOURCE[0]}" "$ROOT/.build/llvm-mingw/.version" <(echo "$SOURCE_SHA256") | shasum -a 256 |
    cut -d ' ' -f 1)"
deliver() {
    install -m 0644 "$BUILT" "$OUTPUT/u-boot.bin"
    install -m 0644 "$ROOT/ThirdParty/u-boot/COPYING" "$OUTPUT/u-boot-COPYING.txt"
}
if [[ -f "$BUILT" && "$(cat "$WORK/inputs" 2>/dev/null)" == "$STAMP" ]]; then
    deliver
    exit 0
fi
rm -f "$WORK/inputs"

# fetch <sha256> <url>...: the archive from the first address that has it, kept while its SHA-256 holds; prints its path.
fetch() {
    local sha256="$1" file="$WORK/downloads/$1.tar.gz" url
    shift
    if echo "$sha256  $file" | shasum -a 256 -c -s 2>/dev/null; then
        printf '%s\n' "$file"
        return
    fi
    mkdir -p "$WORK/downloads"
    for url in "$@"; do
        rm -f "$file.download"
        if ! curl --fail --silent --show-error --location --retry 3 --connect-timeout 30 --speed-limit 10000 \
            --speed-time 60 --output "$file.download" "$url"; then
            echo "warning: $url did not download" >&2
        elif ! echo "$sha256  $file.download" | shasum -a 256 -c -s; then
            echo "warning: $url does not have the SHA-256 its pin names" >&2
        else
            mv "$file.download" "$file"
            printf '%s\n' "$file"
            return
        fi
    done
    rm -f "$file.download"
    echo "error: no address has the file with SHA-256 $sha256" >&2
    exit 1
}

TOOLS="$WORK/tools"
if [[ "$(cat "$TOOLS/.version" 2>/dev/null)" != "$MAKE_SHA256" ]]; then
    archive="$(fetch "$MAKE_SHA256" "${MAKE_URLS[@]}")"
    rm -rf "$TOOLS" "$WORK/make"
    mkdir -p "$TOOLS" "$WORK/make"
    tar -xzf "$archive" -C "$WORK/make" --strip-components 1
    (cd "$WORK/make" && ./configure --disable-nls --without-guile && ./build.sh) >"$WORK/make.log" 2>&1
    install "$WORK/make/make" "$TOOLS/make"
    rm -rf "$WORK/make"
    # U-Boot takes the build's date from GNU date, which it looks for by this name.
    cat >"$TOOLS/gdate" <<'SCRIPT'
#!/bin/sh
[ "$1 $2" = "-u -d" ] || exit 1
epoch=${3#@}
shift 3
exec /bin/date -u -r "$epoch" "$@"
SCRIPT
    chmod +x "$TOOLS/gdate"
    echo "$MAKE_SHA256" >"$TOOLS/.version"
fi

archive="$(fetch "$SOURCE_SHA256" "$(manifest source.url)")"
SOURCE="$WORK/source"
rm -rf "$SOURCE"
mkdir -p "$SOURCE"
tar -xzf "$archive" -C "$SOURCE" --strip-components 1
cd "$SOURCE"
# The archive's files carry the commit's time.
EPOCH="$(stat -f %m Makefile)"
cat "${CONFIGURATION[@]}" >.config
echo "CONFIG_LOCALVERSION=\"-${COMMIT:0:12}\"" >>.config
u_boot() {
    env -i PATH="$TOOLS:$ROOT/.build/llvm-mingw/bin:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$WORK" LC_ALL=C TZ=UTC \
        ${DEVELOPER_DIR:+DEVELOPER_DIR="$DEVELOPER_DIR"} SOURCE_DATE_EPOCH="$EPOCH" \
        make ARCH=arm CROSS_COMPILE=llvm- CLANG_TRIPLE=aarch64-linux-gnu- CC=clang LD=ld.lld HOSTCC=/usr/bin/clang "$@"
}
if ! { u_boot olddefconfig && u_boot -j "${JOBS:-$(sysctl -n hw.ncpu)}" u-boot.bin; } >"$WORK/build.log" 2>&1; then
    tail -n 40 "$WORK/build.log" >&2
    echo "error: U-Boot did not build; its log is $WORK/build.log" >&2
    exit 1
fi
# What the boot of a signed Android image takes, which a renamed option would drop without a word.
for option in AVB_VERIFY LIBAVB ANDROID_BOOTLOADER CMD_BOOT_ANDROID CMD_ENV_VERIFIED_IMPORT CMD_BCB XBC VIRTIO_BLK \
    VIRTIO_PCI; do
    if ! grep -q "^CONFIG_$option=y$" .config; then
        echo "error: U-Boot built without CONFIG_$option" >&2
        exit 1
    fi
done
install -m 0644 u-boot.bin "$BUILT"
printf '%s' "$STAMP" >"$WORK/inputs"
deliver
