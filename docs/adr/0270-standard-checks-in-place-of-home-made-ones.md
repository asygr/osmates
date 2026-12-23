---
status: accepted
date: 2026-12-23
---

# ADR-0270: Checks hold what breaks a user or a release, with standard tools where one exists

## Context

- Over two months the repository gained checks of its own for wording, pixels and process: a regex scan of the
  interface's source, 22 test files that repeated the app's sentences, a byte budget for the MCP tool list, a hand-kept
  table of each module's imports, a sampling probe of the main thread with a CI job of its own.
- A rewrite of a sentence or a screen failed them while nothing was broken, and they caught few faults that review or an
  ordinary test would not.
- The user guide's pages are now `src/content/docs/<page>.mdx` in osmates/docs, and
  `https://osmates.com/docs/known-issues` always has the current list.

## Decision

1. **Interface.** `check-interface.sh` and its exceptions go. `make lint` keeps the String Catalogs' keys
   (`check-catalogs.sh`). Apple's Human Interface Guidelines are the rules, and the code conventions keep what they leave
   open. A screen needs no specimen variants and no Apple app comparison; before and after screenshots stay.
2. **Words.** No test repeats a fixed sentence or bans a character or a word. Tests keep the branches, plurals, formats,
   escaping of a guest's text and the names in it.
3. **MCP.** The 8,000 and 64,000 byte ceilings go: no client OSMates registers with applies them. The limits a client
   does apply stay, 1,024 UTF-16 code units a description, 512 for the opening and 4,096 for the instructions. The skill
   has no byte budget; its `allowed-tools` and the commands and tools it names are still checked.
4. **Imports.** `SharedModuleImportsTests` holds layer rules in place of the table: API and MCP stay in the command line,
   the remote helper, OSMatesACP and OSMatesTesting; Clients, Contracts and XPC stay in the programs; the edition sees
   Domain and Application; the launcher its own wire and host.
5. **Timing.** The Activity table's probe, `make test-timing` and CI's Timing job go. One unit test loads, filters and
   sorts 10,000 rows within seconds.
6. **Debug switches.** The scans of the source for `#if DEBUG` go. `release.sh` still refuses a built app that carries
   one, now `ownGraphicsDriver` too.
7. **Threat model.** `ThreatModelTests` keeps the fuzz coverage: each parser with a target or a reason, each target with
   a corpus, each corpus with a row. The document's headings and phrases are review's.
8. **Release notes.** The notes link `https://osmates.com/docs/known-issues` in place of its text, and no longer have to
   link the Windows agent's page, which that page links. The tag's message is `OSMates <version>`, and `docs.json` goes. A
   tag that names a commit of osmates/docs is still taken.
9. **Announcement.** The Discord post is the version and a link to the GitHub release.
10. **References.** `ReferenceTests` looks up each subcommand, long option and tool the release notes name, without a
    shell parser, values or a list of the site's pages.
11. **Shell.** ShellCheck at warning severity replaces the script that ran `sh -n`.
12. **Probes.** `bridged-helper`, `helper-sandbox`, `quarantine-threads` and `video-decode`, which only ADRs cite, leave
    the tree. They are at
    [`d01cf296b`](https://github.com/osmates/osmates/tree/d01cf296b615f284016b3e69eb3ae3854255e2bd/scripts/probes).
13. **ADRs.** One is for a decision that is hard to reverse, and a later one supersedes it rather than amend it piece by
    piece.

Signing, notarization, the soak, price and association gates, the SBOM, the fuzz corpus, the Sign-off check, the published
schemas' rules and the accessibility audits stay as they are.

## Consequences

- A slow Activity table shows in use, not in CI, unless it is slow by seconds.
- `tools/list` can grow past what a client's plugin budget allows; a review of a new tool looks at its size.
- A Debug switch outside `#if DEBUG` is found when a release is built, not on its pull request.
- The notes of a release show the known issues as they are when read, not as they were.

## Alternatives

- Fix each check's false findings: more code of our own to say what a reviewer sees at once.
- SwiftLint for the interface rules: its custom rules are the same regexes.
