#!/bin/sh
# check-schemas.py over docs/reference, with jsonschema at the versions jsonschema-requirements.txt pins (ADR-0130).
set -eu

cd "$(dirname "$0")/../.."
# shellcheck source=scripts/build/python-venv.sh
. scripts/build/python-venv.sh
pinned_venv .build/schemas scripts/check/jsonschema-requirements.txt
.build/schemas/bin/python -I scripts/check/check-schemas.py docs/reference
