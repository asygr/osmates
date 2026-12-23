#!/usr/bin/env bash
set -euo pipefail

# Checks check-interface.sh --catalog on a fixture: a plain key, an interpolation and a plural each fail when the
# catalog lacks them, and an interpolation matches only a key that differs at its format specifiers. A translation
# whose format specifiers are not its key's fails, and one that only moves its arguments passes. Then the whole
# check on a fixture tree: red as an implicit member fails, and so does an allowed line whose file or offender is gone;
# the system's concentric shapes and glass pass, and a fixed radius in each API, a shadow, a gradient and a blur fail.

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
    if ! output="$("$SCRIPTS/../check/check-interface.sh" --catalog "$WORK/sources" "$1" 2>&1)"; then
        echo "FAIL: refused $1: $output"
        failures=$((failures + 1))
    fi
}

# fails <catalog> <missing key>
fails() {
    local output
    if output="$("$SCRIPTS/../check/check-interface.sh" --catalog "$WORK/sources" "$1" 2>&1)" ||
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
    if output="$("$SCRIPTS/../check/check-interface.sh" --catalog "$WORK/sources" "$WORK/text.xcstrings" 2>&1)" ||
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

# A tree with the check's folders, empty catalogs and an empty allow list; Swift files with no string to extract.
TREE="$WORK/tree"
INTERFACE="$TREE/Packages/OSMatesKit/Sources/OSMatesInterface"
mkdir -p "$TREE/scripts/check/check-interface" "$TREE/OSMates" "$TREE/OSMatesWorker" "$TREE/OSMatesAppLauncher" \
    "$INTERFACE/Resources"
cp "$SCRIPTS/../check/check-interface.sh" "$TREE/scripts/check/"
cp "$SCRIPTS/../check/check-interface/"catalog-{keys,formats}.py "$TREE/scripts/check/check-interface/"
for catalog in "$TREE/OSMates" "$TREE/OSMatesWorker" "$TREE/OSMatesAppLauncher" "$INTERFACE/Resources"; do
    echo '{ "sourceLanguage" : "en", "strings" : {}, "version" : "1.0" }' > "$catalog/Localizable.xcstrings"
done
cat > "$TREE/OSMates/Plain.swift" <<'SWIFT'
import AppKit

let tint = NSColor.labelColor
SWIFT

# tree <allow list> [<file> <line>]: the allow list and one more Swift file in the app's folder, the tree otherwise
# as above.
tree() {
    rm -f "$TREE/OSMates/Extra.swift"
    printf '%s' "$1" > "$TREE/scripts/check/check-interface/allowed.txt"
    if [[ $# -eq 3 ]]; then
        printf 'import AppKit\n\n%s\n' "$3" > "$TREE/OSMates/$2"
    fi
}

# tree_passes <case>
tree_passes() {
    local output
    if ! output="$("$TREE/scripts/check/check-interface.sh" 2>&1)"; then
        echo "FAIL: $1 was refused: $output"
        failures=$((failures + 1))
    fi
}

# tree_fails <case> <words the failure says>
tree_fails() {
    local output
    if output="$("$TREE/scripts/check/check-interface.sh" 2>&1)" || ! grep -qF "$2" <<< "$output"; then
        echo "FAIL: $1 passed or did not say '$2': $output"
        failures=$((failures + 1))
    fi
}

tree ""
tree_passes "a tree with no offender"
tree "" Extra.swift 'func tint(_ isOn: Bool) -> NSColor { isOn ? .systemRed : .labelColor }'
tree_fails "red as an implicit member" "OSMates/Extra.swift:3:"
tree_fails "an offender points to the interface rules" "docs/development/conventions.md#interface-conventions"
tree "OSMates/Extra.swift red" Extra.swift 'func tint(_ isOn: Bool) -> NSColor { isOn ? .systemRed : .labelColor }'
tree_passes "an allowed offender"
tree "OSMates/Gone.swift red"
tree_fails "an allowed line for a file that is gone" "OSMates/Gone.swift red  [no such file]"
tree "OSMates/Plain.swift shadow"
tree_fails "an allowed line for an offender that is gone" "OSMates/Plain.swift shadow  [no such offender left]"

while read -r line; do
    tree "" Extra.swift "$line"
    tree_passes "$line"
done <<'SWIFT'
let shape = ConcentricRectangle()
let shape = ConcentricRectangle(corners: .concentric(minimum: 12), isUniform: true)
let shape = ConcentricRectangle(corners: .concentric(minimum: .fixed(12)))
let view = EmptyView().clipShape(.rect(corners: .concentric, isUniform: true))
let view = EmptyView().containerShape(ConcentricRectangle())
let corners = NSViewCornerConfiguration.uniformCorners(radius: .containerConcentric(8))
let view = EmptyView().buttonStyle(.glass).controlSize(.extraLarge)
let view = EmptyView().buttonStyle(.glassProminent)
let view = GlassEffectContainer { EmptyView().glassEffect(.regular, in: .capsule).glassEffectID(0, in: space) }
let view = EmptyView().buttonBorderShape(.roundedRectangle)
SWIFT

# <rule the failure names> <line>
while read -r rule line; do
    tree "" Extra.swift "$line"
    tree_fails "$line" "[$rule]"
done <<'SWIFT'
rounded-rectangle let shape = RoundedRectangle(cornerRadius: 8)
capsule let view = EmptyView().background(Capsule())
corner-radius let view = EmptyView().clipShape(.rect(cornerRadius: 8))
corner-radius let view = EmptyView().clipShape(.rect(topLeadingRadius: 8, bottomTrailingRadius: 8))
corner-radius let view = EmptyView().clipShape(.rect(corners: .fixed(8)))
corner-radius let view = EmptyView().clipShape(.rect(corners: 8, isUniform: true))
corner-radius let shape = ConcentricRectangle(topLeadingCorner: .fixed(4))
corner-radius let view = EmptyView().buttonBorderShape(.roundedRectangle(radius: 6))
corner-radius let corners = NSViewCornerConfiguration.uniformCorners(radius: .fixed(8))
corner-radius let radius = NSViewCornerRadius.fixed(8)
corner-radius let glass = NSGlassEffectView().cornerRadius
shadow let view = EmptyView().shadow(radius: 4)
gradient let view = EmptyView().background(Color.accentColor.gradient)
gradient let view = EmptyView().background(RadialGradient(colors: [], center: .center, startRadius: 0, endRadius: 1))
gradient let view = EmptyView().symbolColorRenderingMode(.gradient)
blur let view = EmptyView().background(.regularMaterial).blur(radius: 8)
color-literal let color = Color(red: 1, green: 1, blue: 1)
SWIFT

if [[ $failures -gt 0 ]]; then
    exit 1
fi
echo "check-interface.sh: all cases passed."
