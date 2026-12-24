---
status: proposed
date: 2026-12-22
---

# ADR-0262: The remote API is one OpenAPI document, with its Swift code in the repository, for every device

- Will replace what serves a paired Mac and the tailnet browser in
  [ADR-0151](0151-mac-pairing-and-remote-machine-control.md) and [ADR-0174](0174-remote-view-and-control.md) once the
  Mac's server speaks it. Until then both stand.

## Context

- A paired Mac and the browser each have a protocol of their own today, written by hand on both ends. An iPhone, an
  iPad and an Apple Watch app would add a third and a fourth.
- An app from the App Store and the Mac update apart. Either can be the older one, for months.
- What a device asks for can delete a machine or widen what an agent may do. A lock in the app proves nothing to the
  Mac.
- Only documented APIs and open standards may be used ([ADR-0002](0002-public-apis-only.md)).

## Decision

1. **One document.** `Packages/OSMatesRemoteAPI/openapi.yaml`, OpenAPI 3.1, is the only source for operations, fields,
   codes and who may call what. [The remote protocol](../remote-protocol.md) has what it can't say: ports, keys,
   pairing, sockets, confirmations, limits and what may change.
2. **One package.** `Packages/OSMatesRemoteAPI` builds for macOS 26.4, iOS 26 and watchOS 26 and depends on no other
   local package. `OSMatesRemoteAPI` has the generated code, `OSMatesRemoteProtocol` what both sides work out alike,
   `OSMatesScreenWire` the messages of the screen's socket
   ([ADR-0265](0265-the-screens-messages-are-a-format-of-our-own.md)), and `OSMatesFakeMac` a Mac in one process for
   tests and the app's demo, which no program of the Mac may link.
3. **The generated code is in the repository.** Apple's swift-openapi-generator writes it through `make remote-api`, and
   `make test-remote-api` fails when it isn't what the document gives. The generator's own build plugin fails when Xcode
   builds an iPhone app together with its Watch app.
4. **The tools are a package of their own.** The generator, the YAML parser and the rules are in
   `Packages/OSMatesRemoteAPI/Tools`, so they are in no pins, notices or SBOM of a program that links the API. What the
   API itself depends on gets a component in `ThirdParty` with the first program that ships it
   ([ADR-0087](0087-open-source-notices-and-sbom.md)).
5. **The document has rules of its own.** Every operation says its risk and its callers. Every enumeration a Mac answers
   with is open, every object sent to the Mac refuses a member it doesn't know, every list has pages, and nothing answers
   403 or 407, which `URLSession` replaces with an error of its own over mutual TLS. A schema no operation names, for an
   event or what a signed token holds, says with `x-sent-by` who sends it, and the same rules hold for it.
   `contract-check` checks it before it writes code, and a build plugin stops the tools' tests with the fault at the
   document.
6. **A break fails.** `check-breaking.sh` compares the document with the one at the highest release tag: oasdiff for
   paths, fields and types, events and signed tokens too, and `contract-check` for the document's extensions. A beta
   counts as a release, before and after 1.0.0, where
   [ADR-0130](0130-api-versioning-and-published-json-schemas.md) measures against stable releases: an app on a phone
   doesn't update with the Mac.
7. **A confirmation is a signature.** An operation with `x-risk: confirm` answers 401 with a challenge. A device signs
   the request with RFC 9421 and a key that needs Face ID, Touch ID or the passcode; a browser confirms with its passkey.
   An Allow is confirmed the same way. The one exception is a device's Allow for a machine that shares no folder of the
   Mac, for the session ([ADR-0282](0282-one-yes-for-each-machine.md)): that machine holds nothing of the Mac's, and
   its snapshot undoes it. The Mac marks it with `quickAllow` and refuses any other Allow without a confirmation.
8. **Pairing compares six digits** on both screens, also after a QR code, since a photograph of the code would do.
9. **HTTP/1.1, Server-Sent Events and WebSocket.** Events name what to read again and hold nothing. A screen and a
   terminal open with a ticket, since a refused upgrade reaches `URLSession` without a reason.

## Consequences

- An app, the Mac's server and the fake are held to the same types, and an operation the server lacks answers
  `noSuchOperation`, from a default generated for each.
- About 44,000 generated lines are in the repository and change with the document. `.gitattributes` folds them in a
  diff.
- From the first release that has the document, removing or renaming anything in it needs a `/v2`.
- No tool finds a field that keeps its name and type and means something else. Review has to.
- The versions in `Packages/OSMatesRemoteAPI` follow the project's by hand, which `ComponentManifestTests` checks.

## Alternatives

- **Swift types shared as source, without a document.** The browser's page couldn't use them, and nothing would find a
  break between two versions.
- **gRPC or HTTP/2.** The server library can't do HTTP/2 and WebSocket together over TLS, and one event stream for each
  app makes HTTP/1.1's few connections enough.
- **The generator's build plugin**, or a plugin on the shipping package. Xcode then builds and asks to trust the
  generator in every app, and an iPhone app with a Watch app doesn't build.
- **403 with a header of our own for a confirmation.** It never reaches the client over mutual TLS. RFC 9421 covers
  method, target and body and has a field for the challenge.
- **Only the device's name after a QR code.** The name is the caller's word.
- **An operation of ours for resuming an upload.** The IETF draft does it below the document, and `URLSession` speaks it.
- **An option that makes an operation dangerous.** One operation has one risk, so that part is an operation of its own.
