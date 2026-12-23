# shellcheck shell=sh
# Sourced: pinned_venv <folder> <requirements> makes a virtual environment of the requirements, wheels only, each checked
# by its SHA-256, as a release runs beside the signing identities. It is made again only after the requirements change.

pinned_venv() {
    if cmp -s "$2" "$1/requirements.txt"; then return 0; fi
    interpreter=
    # Xcode's python3 is 3.9, and the locks have wheels up to 3.14.
    for candidate in python3 python3.14 python3.13 python3.12 python3.11; do
        if command -v "$candidate" >/dev/null 2>&1 &&
            "$candidate" -c 'import sys; sys.exit(not (3, 11) <= sys.version_info[:2] <= (3, 14))' 2>/dev/null; then
            interpreter="$candidate"
            break
        fi
    done
    if [ -z "$interpreter" ]; then
        echo "error: $2 needs CPython 3.11 to 3.14 on the PATH, such as Homebrew's: brew install python@3.14" >&2
        return 1
    fi
    rm -rf "$1" &&
        "$interpreter" -m venv "$1" &&
        "$1/bin/pip" install --quiet --disable-pip-version-check --require-hashes --only-binary=:all: --no-deps \
            -r "$2" &&
        "$1/bin/pip" check --disable-pip-version-check >&2 &&
        cp "$2" "$1/requirements.txt"
}
