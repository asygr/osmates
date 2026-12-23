# Usage: python3 -I scripts/check/check-interface/catalog-formats.py <catalog.xcstrings>...
# Prints each text of a String Catalog whose format specifiers or ${} placeholders are not its key's and exits 1 if there
# is one. An argument may move, as in "%2$@ of %1$@". Only the source language's plural form for one number may leave its
# number out: in another language the form may also stand for 0 or 21.

import json
import re
import sys

SPECIFIER = re.compile(
    r"%(?:%|(?:(?P<position>[0-9]+)\$)?(?:#@(?P<name>\w+)@|(?P<arg>arg)|"
    r"[0-9]*(?:\.[0-9]+)?(?P<type>@|(?:hh|h|ll|l|q|z|t|j)?[diouxX]|l?[aAeEfFgG]|[cCsSp])))"
)
PLACEHOLDER = re.compile(r"\$\{\w+\}")
ONE_NUMBER = {"zero", "one", "two"}


def arguments(text, substitutions=None, own=None):
    """Position to type, which a substitution's name stands for in a sentence and %arg in its own forms."""
    found = {}
    following = 1
    for match in SPECIFIER.finditer(text):
        if match["name"]:
            substitution = (substitutions or {}).get(match["name"], {})
            position, kind = substitution.get("argNum", following), substitution.get("formatSpecifier", "no argument")
        elif match["arg"]:
            position, kind = own or (following, "%arg")
        elif match["type"]:
            position, kind = int(match["position"] or following), match["type"]
        else:
            continue
        if not match["position"]:
            following += 1
        if found.setdefault(position, kind) != kind:
            found[position] = f"{found[position]} and {kind}"
    return found


def forms(node, is_source=False, leaves_out=False):
    """Each text under a localization, with whether it may leave an argument out."""
    if "stringUnit" in node:
        yield node["stringUnit"]["value"], leaves_out
    for kind, variants in node.get("variations", {}).items():
        for name, variant in variants.items():
            yield from forms(
                variant, is_source, leaves_out or (is_source and kind == "plural" and name in ONE_NUMBER)
            )


def problems(key, entry, source):
    localizations = entry.get("localizations", {})
    original = key
    if entry.get("extractionState") == "extracted_with_value":
        original = next((text for text, _ in forms(localizations.get(source, {}))), key)
    expected, placeholders = arguments(original), set(PLACEHOLDER.findall(original))
    for language, localization in localizations.items():
        is_source = language == source
        substitutions = localization.get("substitutions", {})
        texts = [
            (text, arguments(text, substitutions), expected, leaves_out)
            for text, leaves_out in forms(localization, is_source)
        ]
        for substitution in substitutions.values():
            own = (substitution.get("argNum", 1), substitution.get("formatSpecifier", "no argument"))
            texts += [
                (text, arguments(text, own=own), dict([own]), leaves_out)
                for text, leaves_out in forms(substitution, is_source)
            ]
        for text, found, wanted, leaves_out in texts:
            if not found.items() <= expected.items() or (not leaves_out and not wanted.items() <= found.items()):
                yield language, text, "format specifiers"
            elif set(PLACEHOLDER.findall(text)) != placeholders:
                yield language, text, "placeholders"
        # A phrase for Siri may leave the machine out, and never the app's name.
        for text in localization.get("stringSet", {}).get("values", []):
            found = set(PLACEHOLDER.findall(text))
            if not found <= placeholders or "${applicationName}" not in found:
                yield language, text, "placeholders"


def main(paths):
    failed = False
    for path in paths:
        with open(path, encoding="utf-8") as file:
            catalog = json.load(file)
        for key, entry in sorted(catalog.get("strings", {}).items()):
            for language, text, what in problems(key, entry, catalog["sourceLanguage"]):
                failed = True
                print(f"{path}: {language}: {text!r} has other {what} than {key!r}")
    return 1 if failed else 0


if __name__ == "__main__":
    if len(sys.argv) < 2:
        print(f"usage: {sys.argv[0]} <catalog.xcstrings>...", file=sys.stderr)
        sys.exit(64)
    sys.exit(main(sys.argv[1:]))
