#!/usr/bin/env python3
"""Checks that check-breaking.sh tells harmless changes to the remote API's document from breaking ones."""

import pathlib
import re
import subprocess
import sys
import tempfile

root = pathlib.Path(__file__).resolve().parents[2]
document = root / "Packages/OSMatesRemoteAPI/openapi.yaml"
check = root / "scripts/check/check-breaking.sh"
text = document.read_text()


def after(marker, old, new):
    start = text.index(marker)
    assert old in text[start:], (marker, old)
    return text[:start] + text[start:].replace(old, new, 1)


def renamed(schema, old, new):
    start = text.index(f"    {schema}:\n")
    end = start + re.search(r"\n    \w", text[start + 4 :]).start() + 4
    block, count = re.subn(rf"(?<=[\[ ]){old}(?=[,\]:])", new, text[start:end])
    assert count, (schema, old)
    return text[:start] + block + text[end:]


start = "operationId: startMachine\n"
fine = {
    "no change": text,
    "a new optional field in an answer": after("    MachineSummary:\n", "        name: { type: string }\n", "        name: { type: string }\n        mood: { type: string }\n"),
    "a new required field in an answer": after("    Hello:\n", "required: [apiVersions, isPaired]\n      properties:\n", "required: [apiVersions, isPaired, mood]\n      properties:\n        mood: { type: string }\n"),
    "a new optional field in a request": after("    CloneRequest:\n", "        name: {", "        color: { type: string }\n        name: {"),
    "a new value of an open enumeration": after("    MachineState:\n", "offline]", "offline, hibernating]"),
    "a new problem code": after("    ProblemCode:\n", "- noKeptPassword\n", "- noKeptPassword\n            - noTea\n"),
    "a new event kind": after("    EventKind:\n", "            - macChanged\n", "            - macChanged\n            - teaReady\n"),
    "a new field of an event": after("    Event:\n", "        jobId: {", "        teaId: { type: string }\n        jobId: {"),
    "a new claim in a question": after("    QuestionClaims:\n", "        exp: {", "        nbf: { type: integer }\n        exp: {"),
    "a new optional claim in an answer": after("    AnswerClaims:\n", "        digest: {", "        nbf: { type: integer }\n        digest: {"),
    "a new schema that is sent": after("    EventKind:\n", "    Event:\n", "    TeaClaims:\n      type: object\n      x-sent-by: mac\n      properties: { tea: { type: string } }\n    Event:\n"),
    "a confirmation where none was": after(start, "x-risk: none", "x-risk: confirm"),
    "a confirmation where there is no key": after("operationId: takeControl\n", "x-risk: none", "x-risk: confirm"),
    "a confirmation for a PATCH, once it may be sent twice": after("operationId: updateSettings\n", "x-risk: none", "x-risk: confirm\n      x-repeat: safe"),
    "a new member of a question that says what it widens": after("    Question:\n", "            shares: {", "            camera: { type: boolean, x-widens: true }\n            shares: {"),
    "a new caller": after("operationId: startMachine\n", "x-callers: [device, browser]", "x-callers: [device, watch, browser]"),
}
breaking = {
    "an operation gone": text[: text.index("  /v1/machines/{machineId}/usage:")] + text[text.index("  # Power\n") :],
    "an optional field gone from an answer": after("    MachineSummary:\n", "        systemTitle: { type: string", "        systemName: { type: string"),
    "a required field turned optional": after("    MachineSummary:\n", "required: [id, name, state, actions, isTemplate]", "required: [id, name, state, actions]"),
    "a field of another type": after("    MachineSummary:\n", "cpuCount: { type: integer }", "cpuCount: { type: string }"),
    "a new required field in a request": after("    CloneRequest:\n", "required: [name]", "required: [name, snapshotId]"),
    "a field gone from a request": after("    CloneRequest:\n", "        snapshotId: {", "        snapshot: {"),
    "a new required parameter": after("operationId: getMachineUsage\n", "      responses:", "      parameters: [{ name: unit, in: query, required: true, schema: { type: string } }]\n      responses:"),
    "a lower limit": after("    Limit:\n", "maximum: 200", "maximum: 50"),
    "an enumeration closed": after("    MachineState:\n", "        - type: string\n    System:", "    System:"),
    "a known state gone": after("    MachineState:\n", "suspended, offline]", "suspended]"),
    "a problem code gone": after("    ProblemCode:\n", "            - noKeptPassword\n", ""),
    "a member of a question that doesn't say": after("    Question:\n", "            shares: {", "            camera: { type: boolean }\n            shares: {"),
    "a request object that takes anything": after("    CloneRequest:\n", "      additionalProperties: false\n", ""),
    "an event gone": after("    EventKind:\n", "            - jobChanged\n", ""),
    "an event renamed": after("    EventKind:\n", "            - questionChanged\n", "            - askChanged\n"),
    "a field of an event renamed": renamed("Event", "machineId", "machine"),
    "a claim of a question renamed": renamed("QuestionClaims", "iat", "at"),
    "a claim of a closing turned optional": after("    ClosingClaims:\n", "required: [iss, aud, jti, iat, closing]", "required: [iss, aud, iat, closing]"),
    "a new required claim in an answer": after("    AnswerClaims:\n", "required: [iss, aud, jti, iat, question, digest, decision]\n      properties:\n", "required: [iss, aud, jti, iat, question, digest, decision, nbf]\n      properties:\n        nbf: { type: integer }\n"),
    "a claim gone from an answer": renamed("AnswerClaims", "digest", "hash"),
    "a schema nobody is said to send": after("    ClosingClaims:\n", "      x-sent-by: mac\n", ""),
    "a caller refused": after(start, "x-callers: [device, browser]", "x-callers: [device]"),
}

failures = 0
for breaks, changes in ((False, fine), (True, breaking)):
    for name, changed in changes.items():
        with tempfile.TemporaryDirectory() as folder:
            new = pathlib.Path(folder) / "openapi.yaml"
            new.write_text(changed)
            run = subprocess.run([check, document, new], capture_output=True, text=True, timeout=300)
        if run.returncode != int(breaks):
            failures += 1
            print(f"check-breaking.sh {'passes' if breaks else 'refuses'} {name}:\n{run.stdout}{run.stderr}")

with tempfile.TemporaryDirectory() as folder:
    run = subprocess.run([check, pathlib.Path(folder) / "none.yaml"], capture_output=True, text=True, timeout=300)
    if run.returncode != 0 or "::notice" not in run.stdout:
        failures += 1
        print(f"check-breaking.sh without an older document:\n{run.stdout}{run.stderr}")

print(f"test-check-breaking: {len(fine)} harmless and {len(breaking)} breaking changes, {failures} wrong")
sys.exit(failures > 0)
