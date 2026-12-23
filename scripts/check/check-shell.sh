#!/bin/sh
# ShellCheck over every shell script of the repository. Skipped without shellcheck.
set -eu

cd "$(dirname "$0")/../.."
if ! command -v shellcheck >/dev/null 2>&1; then
    echo "check-shell: skipped, shellcheck is not installed: brew install shellcheck"
    exit 0
fi
set --
list=$(git ls-files --cached --others --exclude-standard '*.sh' scripts/test/fakes)
for path in $list; do
    if [ -f "$path" ] && head -n 1 "$path" | grep -q 'sh$'; then
        set -- "$@" "$path"
    fi
done
shellcheck --severity=warning "$@"
