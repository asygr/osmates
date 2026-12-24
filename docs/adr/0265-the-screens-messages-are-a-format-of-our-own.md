---
status: proposed
date: 2026-12-23
---

# ADR-0265: A machine's screen, sound and input go over one WebSocket in a small format of our own, in a module without dependencies

- Will replace the view's messages of [ADR-0174](0174-remote-view-and-control.md), for a paired Mac and the browser,
  once the Mac's server and both viewers speak it. Until then those stand.

## Context

- An iPhone, an iPad, another Mac and a browser show a machine and send it input over the remote API
  ([ADR-0262](0262-one-remote-api-from-an-openapi-document.md)), whose document can't describe what goes over a socket.
- `URLSession` and every browser speak WebSocket. No standard says what a screen with sound, a clipboard and input
  looks like in one.
- The machine's worker makes the pictures and takes the input, and holds the guest. What it links should be small.
- Somebody on the network can hold a connection back and let it go later.
- An app and the Mac update apart.

## Decision

1. **One WebSocket for each view**, subprotocol `v1.screen.osmates.com`. A message is a type byte and fixed fields.
   [The remote protocol](../remote-protocol.md#51-the-screen-v1screenosmatescom) has every message, limit and rule.
2. **What is in the messages is standard**: H.264 or HEVC as `avcC` and `hvcC` have it, which VideoToolbox and WebCodecs
   take as it is, Opus, PNG, HID usages for keys, and RFC 6381 names for codecs. The type byte, the order of fields and
   the marks are ours.
3. **A module of its own.** `OSMatesScreenWire` in `Packages/OSMatesRemoteAPI` has the messages, the limits and
   `InputClock`, for macOS, iOS and watchOS. It depends on no other module, so the worker links it without the OpenAPI
   runtime. `SharedModuleImportsTests` checks that.
4. **The browser has its own reader and writer**, `Browser/screen-wire.js`, a plain JavaScript module that a page loads
   as it is.
5. **One file of vectors.** `Vectors/screen.txt` has the bytes of each message, of messages to refuse and of a later
   version's, and every limit and code. The tests in Swift and JavaScript read it, and so does the fuzz target
   `screen-messages` ([ADR-0103](0103-fuzzing-parsers-of-untrusted-data.md)).
6. **A writer refuses what a reader refuses.** `encoded()` throws for a text, a picture or a list past its limit, since
   those come from a guest.
7. **Input has an age.** Each carries the time of its event, and the Mac bounds the distance between the clocks with
   marks. Late input ends the view.

## Consequences

- A change to a message is a change in Swift, in JavaScript, in the vectors and in the protocol's page. The tests fail
  until the first three agree. Nothing checks the page.
- From the first release that has it, version 1 only gains types, and fields at the end of a message without data.
- The format has no congestion control of its own beyond TCP's. The Mac decides what to send from the viewer's answers.
- TCP delivers in order, so one lost packet holds the pictures behind it.
- Running the browser's test needs Node, which CI installs.

## Alternatives

- **WebRTC.** It has congestion control made for video, but Apple's SDK has it only inside WebKit, and a library for the
  app and the worker is large. It comes back if a cellular network's losses stop the picture for too long.
- **RFB** (RFC 6143). It has no H.264 or HEVC and no sound in the standard, and no time on an input.
- **The view's messages of today.** They have no sound and one display for each view, and they lie in the Mac's Domain
  module, which builds for no iPhone.
- **Messages in the OpenAPI package's main module.** The worker would link the runtime and 44,000 generated lines for a
  few hundred.
- **Protocol Buffers or CBOR.** Either is a dependency in the worker, the app and the page, for messages of a few
  numbers and at most one block of bytes.
