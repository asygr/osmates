#!/bin/sh
# osmates-net, the network helper of VPN Compatible machines (ADR-0300), with the Go release its go.mod names.
# Usage: scripts/build/build-network-helper.sh <output folder>
set -eu

if [ $# -ne 1 ]; then
    echo "usage: $0 <output folder>" >&2
    exit 64
fi
command -v go >/dev/null || {
    echo "error: Go is not installed: brew install go" >&2
    exit 1
}
mkdir -p "$1"
output=$(cd "$1" && pwd)
cd "$(dirname "$0")/../../osmates-net"
CGO_ENABLED=0 GOOS=darwin GOARCH=arm64 GOTOOLCHAIN=auto \
    go build -mod=readonly -trimpath -buildvcs=false -ldflags "-s -w" -o "$output/osmates-net" .
# make compares the folder's date with the sources'.
touch "$output"
