---
status: proposed
date: 2026-12-23
---

# ADR-0267: The worker speaks the screen's messages, and the remote helper carries them and tells when each came

- Will replace [ADR-0174](0174-remote-view-and-control.md)'s encoder, its pacing and its relay for a paired Mac and the
  browser, once both viewers speak the remote API. Until then those stand, and both kinds share one canvas and one
  limit.

## Context

- A viewer's screen, sound and input go over one WebSocket
  ([ADR-0265](0265-the-screens-messages-are-a-format-of-our-own.md)). `osmates-remoted` has the socket and the device's
  key, the machine's worker has the picture, the encoder and the input, and `osmatesd` decides who may.
- A late key or click must not reach a machine once the device is gone, was removed or lost control, also when the
  worker was hung and goes on later.
- An iPhone is on slow and long paths. Every picture that waits on the way makes all later ones old.
- A device that is paired can still be hostile, and a guest makes what is in the pictures.

## Decision

1. **The worker reads and writes every message.** `osmatesd` takes a socket pair from it and gives the other end to
   `osmates-remoted`, as for a view. The helper reads no message. It adds what only it knows, in `ScreenLink`: that the
   WebSocket is up, when each message came, on a clock both processes read alike, and a ping's way there and back.
2. **The pair's end is the closed flag.** The helper closes its end before anything else when a device is removed, a
   socket ends or a rule is broken. The worker asks the kernel with `poll` inside the lock that hands input to the
   machine, so no input waits between the end and the news of it.
3. **A ticket opens the view at once**, for the ID that [`osmatesd` admitted](0266-osmatesd-decides-for-the-remote-api.md)
   the request as. `openView` has the worker's answer and every reason against it. A ticket is
   good for 30 seconds, once, for its device, and its end closes the pair. So does the device's removal.
4. **The first request may be the upgrade.** NIO's typed upgrader looks at it in front of Hummingbird, whose own setup
   has no place for one that depends on the TLS peer. `RemoteConnectionHandler` checks the handshake and the ticket
   first: NIO's handler loses a request it can't upgrade. Any other request that asks for an upgrade goes on as a plain
   one, gets its answer, such as `openSocket`'s, and ends the connection.
5. **`OSMatesScreen` is a module for the worker alone**, over the canvas `OSMatesVideo` fills. A session and its
   pictures have a queue each, so input waits for no picture and neither for the cooperative pool.
6. **Pictures are left out before the encoder, never after it.** `Pacer` works out the path's rate from each frame's
   size and its answer, and starts a frame only when it would wait at most 10 ms behind older ones. No probe traffic.
7. **OSMates picks each frame's quantizer.** `PictureChange` counts what is new in a picture, `Quantizer` makes a new
   page as coarse as the path needs, and a picture that stays is sharpened in a few frames and then costs nothing. The
   encoder's own rate control would spread a page over many frames.
8. **One hardware session for each viewer**, H.264 unless it takes only HEVC, at most 5,184,000 pixels, made on a
   thread of its own. A viewer that looks away holds none. Key frames and new sessions are limited in time, since a
   viewer can ask for either as often as it likes. A session that takes a picture and gives nothing for 2 seconds is
   replaced.
9. **While an agent drives, a viewer's input is dropped** and the agent goes on. A tap on a phone is no wish to stop it.
   Releases always pass. The guest has one relative mouse, so each report on it has the buttons of every caller, the
   Mac's window among them.
10. **Sound comes from the engine's sound card**, as Opus by the system's converter. Silence isn't sent, and sound that
    would come late is left out. A packet's time comes from the samples before it, and anew after a pause.
11. **The listener sends small segments at once** (`TCP_NODELAY`). Otherwise the end of a picture would wait a round
    trip for the answer to the one before.

## Consequences

- The helper needs no change when a message is added.
- A Virtualization.framework machine has no sound here: the framework plays it and gives no samples.
- The guest's pointer is in an engine machine's picture. Elsewhere the viewer draws one.
- One display for each machine, as for a view.
- A lost packet holds everything behind it, as TCP does.
- Hummingbird's WebSocket package isn't used, and SwiftNIO's own is linked already.

## Alternatives

- **The helper reads the messages.** Input would be parsed next to the network and its limits kept in two processes, and
  the answers to frames would reach the pacer late.
- **A message for the end**, instead of the socket's. It waits behind the input that came before it.
- **The encoder's own rate control, with probes for the path.** In the measurements a new page took several times as
  long to be readable on a slow path.
- **The view's stream with new messages.** Its ledger allows two frames on the way, which fills no long path, and its
  bit rate follows delays measured on two clocks.
