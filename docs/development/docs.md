# Write and update docs

Update the generated reference and architecture decisions alongside behavior changes.

## User guide

The user guide is in [osmates/docs](https://github.com/osmates/docs)
([ADR-0214](../adr/0214-user-guide-in-its-own-repository.md)). Its
[STYLE.md](https://github.com/osmates/docs/blob/main/STYLE.md) has the voice and picture rules.

- Every page is written whole, as if new, for someone who never saw an older version. When behavior changes, rewrite the
  section or page it touches. Never append a note or patch a sentence on.
- A change in behavior opens a draft pull request in osmates/docs that names this repository's pull request, such as
  `osmates/osmates#123`. It is marked ready once that merges.
- Link a page by `https://osmates.com/docs/<page>`, such as `https://osmates.com/docs/known-issues`.

## Architecture decisions

A decision that is hard to reverse needs an ADR: the process model, module boundaries, platform requirements, a format or
protocol. What the code or a test already says needs none.
Use [the ADR index](../adr/README.md) and [template](../adr/template.md), choose the next number and explain the
context, decision and consequences. Keep the number in the filename and link the new record from the index.
Do not rewrite an accepted decision. Supersede it with a new ADR rather than amend it piece by piece.
See [ADR-0001](../adr/0001-record-architecture-decisions.md).

## Generated reference

Run `make docs-reference` after a command, option, MCP tool or template's defaults change, and commit its output in
`docs/reference`.
This includes `api.json`, `schemas/` and `requirements.json`, the deployment target and each template's defaults
and minimums. `ReferenceTests` checks that the `osmates` commands, options and tools the release notes name are in
that reference, and `RequirementsReferenceTests` checks `requirements.json` against
`MachineTemplate.catalog()`. osmates/docs copies the reference.
For compatibility checks and schema conventions, see [API changes](conventions.md#api-changes).
`managed-preferences.json` and `managed-preferences.mobileconfig` are written by hand: update both when a `ManagedKey`
changes, and `ManagedProfileTests` checks them against it.

See also: [Development docs](index.md), [Code conventions](conventions.md), [Releasing](releasing.md).
