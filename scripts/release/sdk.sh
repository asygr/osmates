#!/bin/bash
# The Python and TypeScript SDKs' packages: their version against the tag, their files, and the tests on what a person
# installs. .github/workflows/sdk-release.yml publishes what pack writes.
set -euo pipefail

cd "$(dirname "$0")/../.."

usage() {
    echo "usage: sdk.sh check-tag <sdk-vX.Y.Z> | pack <folder> | test <folder>" >&2
    exit 64
}

python_version() {
    python3 -c 'import sys, tomllib; print(tomllib.load(open(sys.argv[1], "rb"))["project"]["version"])' \
        sdk/python/pyproject.toml
}

check_tag() {
    local version="${1#sdk-v}" python typescript
    python="$(python_version)"
    typescript="$(node -p 'require("./sdk/typescript/package.json").version')"
    if [[ "$1" != "sdk-v$version" || "$python" != "$version" || "$typescript" != "$version" ]]; then
        echo "sdk.sh: $1 isn't the SDKs' version: Python has $python, TypeScript $typescript" >&2
        exit 1
    fi
    grep -q "^## \[$version\]" sdk/CHANGELOG.md || {
        echo "sdk.sh: sdk/CHANGELOG.md has no notes for $version" >&2
        exit 1
    }
}

pack() {
    mkdir -p "$1/python" "$1/typescript"
    local out tools
    out="$(cd "$1" && pwd)"
    tools="$(mktemp -d)"
    python3 -m venv "$tools"
    "$tools/bin/pip" install --quiet build==1.6.1 twine==7.0.0
    "$tools/bin/python" -m build --outdir "$out/python" sdk/python
    "$tools/bin/twine" check --strict "$out"/python/*
    (cd sdk/typescript && npm ci --ignore-scripts --no-audit --no-fund && npm pack --pack-destination "$out/typescript")
    rm -rf "$tools"
}

test_packages() {
    local packages environment
    packages="$(cd "$1" && pwd)"
    environment="$(mktemp -d)"
    python3 -m venv "$environment/python"
    "$environment/python/bin/pip" install --quiet "$(echo "$packages"/python/*.whl)[anthropic,openai,harbor]"
    (cd "$environment" && python/bin/python -c 'import osmates, osmates.anthropic, osmates.harbor, osmates.openai')
    (cd sdk/python && PYTHONDONTWRITEBYTECODE=1 "$environment/python/bin/python" -m unittest discover -s tests)
    mkdir "$environment/typescript"
    (cd "$environment/typescript" && npm init --yes > /dev/null &&
        npm install --ignore-scripts --no-audit --no-fund "$packages"/typescript/*.tgz &&
        node --input-type=module -e 'await import("@osmates/sdk")')
    rm -rf "$environment"
}

case "${1:-}" in
check-tag) [[ $# == 2 ]] || usage; check_tag "$2" ;;
pack) [[ $# == 2 ]] || usage; pack "$2" ;;
test) [[ $# == 2 ]] || usage; test_packages "$2" ;;
*) usage ;;
esac
