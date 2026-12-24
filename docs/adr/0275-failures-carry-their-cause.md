---
status: proposed
date: 2026-12-23
---

# ADR-0275: A failure carries its cause, and the app words it in the language of the person who reads

## Context

osmatesd worded every failure, notice and pause in English and sent the sentence
([ADR-0104](0104-shared-errors-and-recovery-actions.md)). The app shows its own text in the person's language, so a
Vietnamese window quoted English, and English pieces landed inside translated sentences.

- osmatesd starts at login, serves several clients and keeps creations on disk. It does not know who reads.
- `LocalizedStringResource` is Codable but not Hashable, and its JSON holds a path to a bundle of the process that made
  it.
- Logs, the audit trail, MCP, JSON and the command line are read by programs and quoted in bug reports, so they stay
  English. Their numbers and dates followed the Mac's region.
- A sentence can quote the guest, whose words are marked and escaped
  ([ADR-0102](0102-guest-content-is-marked-and-bounded.md)).

## Decision

1. **The cause travels.** `ServiceError` moves to `OSMatesDomain`. `Explanation` keeps its English fields and gains
   `cause`, an `ExplanationCause`: the service error, or one of the few causes that are no error, such as a machine left
   out at login. `ServiceError` holds a `FailureReason` where it held a sentence: the error of a snapshot, a
   configuration, a share and so on, or text. A notice, a pause, a USB warning and a snapshot's origin were typed
   already or are now.
2. **One wording for each case.** Each cause has `description(in:)` or `explanation(in:)`, which takes a `Wording`: a
   bundle and a locale. The sentence is a `String.LocalizationValue` beside its case in `OSMatesDomain`. It is the
   English text and the key of its translation.
3. **English.** `Wording.english` looks a sentence up in OSMatesCore's own bundle, which has no catalog, and formats
   with `en_US_POSIX`. `description` and every property without a wording use it, so a surface that names no wording is
   English on every Mac. Lists take the locale's form, with a comma before the last "and". Foundation puts bidi
   isolates around a sentence's arguments once one holds a right-to-left character; English drops them, so a program
   finds a name as it is, and the app keeps them.
4. **The app and the worker.** `Wording.app` is `OSMatesInterface`'s bundle and the current locale. A view shows
   `Explanation.shown`. The translations of OSMatesCore's sentences are in `OSMatesInterface`'s catalog, and
   `sync-strings.sh` reads the strings of both targets into it. Xcode extracts strings only from a package's targets
   with resources, so the Makefile builds with `SWIFT_EMIT_LOC_STRINGS=YES`.
5. **Whole sentences.** A sentence is never joined from pieces; a cause inside one is a clause after its colon, and
   whole sentences can follow each other. A count picks between a sentence for one and one for more, since English has
   no catalog; the catalog varies the second by the language's plural rules. A job's progress is typed the same way.
6. **The guest's words** go into a sentence between ASCII's start and end of text, which `words.guest(_:)` takes out
   of them and puts around them, and which `HostText` splits the sentence on. The mark holds wherever a translation puts
   them. `AttributedString(localized:)` could carry it too, but reads the sentence and the names in it as Markdown.
7. **What stays English in the app:**
   - the words of the guest, of a program that failed, of a server, and of Virtualization.framework, vmnet and the
     engine, such as why saved memory did not load or a Rosetta set-up failed;
   - the reasons only an agent, a script or a malformed request can reach;
   - what a check of the audit trail finds, its gaps and removed files included, as the trail itself is English and an
     auditor compares both;
   - why a file of osmatesd or the app cannot be read or written, inside a sentence that is worded, such as an ssh
     configuration or the acknowledgments a broken copy lacks;
   - at which step macOS' set-up stopped and what its screen showed, after the sentence that it failed;
   - what osmatesd says of a running or stopping machine, which `osmates` and the log show and the app does not;
   - the technical detail behind a roaming store's failure, which the log and the audit trail keep;
   - why osmatesd refuses the launcher of a Windows app, a program of its own that does not carry these sentences;
   - an explanation without a cause, such as one another Mac sent;
   - what an osmatesd of another build says while an update waits for it, its machines' states included
     ([ADR-0093](0093-daemon-updates-restore-running-machines.md)). Those messages keep their form between builds.
8. **The system's own errors.** `localizedDescription` follows the languages of the process that asks. It is quoted as
   that process read it and is not translated again. osmatesd, `osmates` and `osmates-remoted` have English alone, so
   theirs is English. The worker follows the app's language, so an error macOS gave the worker can reach MCP and the
   log in that language inside an English sentence. The case and its code stay the same.
9. **The API's JSON and saved files.** The API's JSON keeps the code, the kind and the message, and never the cause. A
   reason in a machine's status, such as why it is off, its agent does not answer or a share is not seen, is its
   English there, and so is a job's progress. Saved files keep the cause. A cause this build does not know, as after a
   return to an earlier build, reads as none: a creation then shows its saved English, and a machine shows no reason.
   A reason saved as plain English still opens.
10. **Names the app saves.** An automatic snapshot is saved under its English name, which the command line and MCP find
    it by. The app words its origin instead while the name is still that one, whatever time zone's clock its minute is
    from. The list sorts and Quick Look titles by the worded name; Copy gives the saved one, which a command takes.

## Consequences

- A new failure needs a case and its sentence in one place, and its translation in one catalog. The interface's tests
  word every sample of `ServiceError` with each sentence of the catalog marked, so one that is missing there, or a view
  that shows the English, fails.
- osmatesd and the app must share a build to read a cause, as for every message but the update's.
- Two people with different languages read the same failure each in their own.
- `ServiceError` is large and now sits in the module every program links. It moved with its words and has no new
  dependency.

## Alternatives

- **`LocalizedStringResource` in the message.** Not Hashable, and tied to a bundle path of the sender.
- **osmatesd words in the client's language.** The language would go with each request, and a kept creation or notice
  would hold the language of whoever asked first.
- **A key and arguments.** Loses the compiler's check that every case has words.
- **A catalog in OSMatesCore.** Every program would carry the translations, and English surfaces would follow the Mac's
  languages unless each lookup forced English.
