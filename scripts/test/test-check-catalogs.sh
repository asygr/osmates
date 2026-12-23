#!/usr/bin/env bash
set -euo pipefail

# A plain key, an interpolation and a plural each fail when the catalog lacks them, and an interpolation matches only a
# key that differs at its format specifiers. A translation whose format specifiers are not its key's fails, and one that
# only moves its arguments passes.

SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/sources"
failures=0

cat > "$WORK/sources/Fixture.swift" <<'SWIFT'
import SwiftUI

struct Fixture: View {
    let name: String
    let count: Int

    var body: some View {
        Text("Plain words")
        Text("Hello \(name)")
        Text(String(localized: "\(count) CPUs"))
    }
}
SWIFT

cat > "$WORK/full.xcstrings" <<'JSON'
{
  "sourceLanguage" : "en",
  "strings" : {
    "%lld CPUs" : {
      "localizations" : {
        "en" : {
          "variations" : {
            "plural" : {
              "one" : { "stringUnit" : { "state" : "translated", "value" : "%lld CPU" } },
              "other" : { "stringUnit" : { "state" : "translated", "value" : "%lld CPUs" } }
            }
          }
        }
      }
    },
    "Hello %@" : {},
    "Plain words" : {}
  },
  "version" : "1.0"
}
JSON

# catalog <name> <jq filter>: the full catalog changed by the filter.
catalog() {
    jq "$2" "$WORK/full.xcstrings" > "$WORK/$1.xcstrings"
    echo "$WORK/$1.xcstrings"
}

passes() {
    local output
    if ! output="$("$SCRIPTS/../check/check-catalogs.sh" "$WORK/sources" "$1" 2>&1)"; then
        echo "FAIL: refused $1: $output"
        failures=$((failures + 1))
    fi
}

# fails <catalog> <missing key>
fails() {
    local output
    if output="$("$SCRIPTS/../check/check-catalogs.sh" "$WORK/sources" "$1" 2>&1)" ||
        ! grep -qxF "  $2" <<< "$output"; then
        echo "FAIL: $1 passed or did not name '$2': $output"
        failures=$((failures + 1))
    fi
}

passes "$WORK/full.xcstrings"
fails "$(catalog plain 'del(.strings["Plain words"])')" "Plain words"
fails "$(catalog interpolated 'del(.strings["Hello %@"])')" "Hello %arg"
fails "$(catalog plural 'del(.strings["%lld CPUs"])')" "%arg CPUs"
fails "$(catalog other-words '.strings["Hello there %@"] = {} | del(.strings["Hello %@"])')" "Hello %arg"

# text <key> <localization> [<language>]: the full catalog with one more key, translated so into Vietnamese or the
# language.
text() {
    jq --arg key "$1" --argjson localization "$2" --arg language "${3:-vi}" \
        '.strings[$key] = { localizations: { ($language): $localization } }' "$WORK/full.xcstrings" \
        > "$WORK/text.xcstrings"
}

# value <text>
value() { jq -n --arg value "$1" '{ stringUnit: { state: "translated", value: $value } }'; }

# text_fails: names the key's text as one that takes other arguments.
text_fails() {
    local output
    if output="$("$SCRIPTS/../check/check-catalogs.sh" "$WORK/sources" "$WORK/text.xcstrings" 2>&1)" ||
        ! grep -qF "takes other arguments than its key" <<< "$output"; then
        echo "FAIL: $1 passed: $output"
        failures=$((failures + 1))
    fi
}

while IFS='|' read -r key translation; do
    text "$key" "$(value "$translation")"
    passes "$WORK/text.xcstrings"
done <<'TEXTS'
%@ of %@|%@ trong %@
%@ of %@|%2$@ có %1$@
%lld of %@|%2$@ có %1$lld
%lld%% of %@|%lld%% của %@
100% of it|100% của nó
Start ${machine}|Khởi động ${machine}
TEXTS

while IFS='|' read -r key translation; do
    text "$key" "$(value "$translation")"
    text_fails "'$translation' for '$key'"
done <<'TEXTS'
%@ of %@|%@
%lld of %@|%@ có %lld
%lld of %@|%2$lld có %1$@
%@ of %@|%1$@ có %1$@
%@ of %@|%1$@ có %3$@
Plain|%@
%lld files|%@ tệp
Start ${machine}|Khởi động máy ảo
TEXTS

one='{ "variations": { "plural": {
    "one": { "stringUnit": { "value": "One file" } }, "other": { "stringUnit": { "value": "%lld files" } } } } }'
text "%lld files" "$one" en
passes "$WORK/text.xcstrings"
text "%lld files" "$one"
text_fails "a translated plural whose one form has no number"
text "%lld files" '{ "variations": { "plural": { "other": { "stringUnit": { "value": "Các tệp" } } } } }'
text_fails "a plural without its number"

# files <language> <sentence> <plural forms> [<argument>]: "%@ has %lld files" with the files as a substitution.
files() {
    text "%@ has %lld files" "$(value "$2" | jq --argjson forms "$3" --argjson argument "${4:-2}" '.substitutions.files =
        { argNum: $argument, formatSpecifier: "lld",
          variations: { plural: ($forms | map_values({ stringUnit: { value: . } })) } }')" "$1"
}

files vi '%1$@ có %#@files@' '{ "other": "%arg tệp" }'
passes "$WORK/text.xcstrings"
files en '%1$@ has %#@files@' '{ "one": "one file", "other": "%arg files" }'
passes "$WORK/text.xcstrings"
files vi '%1$@ có %#@files@' '{ "other": "các tệp" }'
text_fails "a substitution without its number"
files vi '%1$@ có %#@files@' '{ "one": "một tệp", "other": "%arg tệp" }'
text_fails "a translated substitution whose one form has no number"
files vi 'Có %#@files@' '{ "other": "%arg tệp" }'
text_fails "a substitution without the other argument"
files vi '%1$@ có %#@files@' '{ "other": "%arg tệp" }' 1
text_fails "a substitution for another argument"

if [[ $failures -gt 0 ]]; then
    exit 1
fi
echo "check-catalogs.sh: all cases passed."
