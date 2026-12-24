---
status: accepted
date: 2026-12-23
---

# ADR-0268: One viewer module for iOS and macOS shows a machine's screen and sends input to it

## Context

- An iPhone, an iPad and another Mac show a machine's screen over the same WebSocket
  ([the remote protocol](../remote-protocol.md)). The order of answers, when input may go, a stall, and what happens
  after a lost network are the same on each.
- Fingers, a pointer and a keyboard on screen are different on each.
- A person has to see at once that the picture is old, and nothing may reach the machine once control ended.
- An iPhone's decoder gives pictures in a compressed layout that the CPU can't read.
- The demo and App Review have no Mac.

## Decision

1. **`OSMatesScreenViewer` in `Packages/OSMatesRemoteAPI` is the viewer without its views**, for iOS and macOS. It
   depends on `OSMatesScreenWire` alone. `ScreenViewer` is the state a view shows. Pinch, touch, keyboards and words are
   each app's.
2. **It reads from a `ScreenChannel`**: receive, send, ping, close. `WebSocketChannel` is the real one over the app's
   own `URLSession`, so the module knows no keys and no addresses. The app opens a channel for each try, which takes a
   new ticket.
3. **The system's layer decodes and shows.** H.264 and HEVC go as they came to `AVSampleBufferDisplayLayer`, and nothing
   in the app reads a pixel of them. A frame that the layer refuses asks for a key frame.
4. **It waits for the Mac's word before it sends input.** Input goes only while the Mac says that it takes it, the first
   mark is answered and the picture isn't stalled. At most 64 inputs are unanswered. Moves that wait become one.
5. **A return of control stops input in the viewer first**, then asks the Mac. If the Mac refuses, input goes on, and
   the viewer first lets go of the keys and buttons the machine still has down.
6. **Two seconds of silence send a ping. A ping or an input without an answer for three seconds is a stall.** The
   picture dims and input stops, but the person keeps control and the keyboard. A view silent for 30 seconds closes and
   opens again.
7. **A stall drops the input that waits in the viewer**, and the person is told. What was already sent can still land:
   the Mac takes it if it is less than three seconds old, and otherwise ends the view, which is told too. Once the Mac
   answers, the viewer lets go of what the machine still has down.
8. **It pauses in the background and when another view covers it**, and opens again on return. A lost network opens it
   again without end. A refusal ends it until the person tries again or the machine runs.
9. **The stream of the demo and of tests is in the package.** `OSMatesFakeMac` encodes real H.264 and Opus and answers
   typing and clicks, through the same channel. A test of the client carries it over TLS in a real WebSocket.
10. **The app's inner layers may import it.** A Mac's connection opens a channel, so Application imports the viewer.
    Presentation imports the wire's types too, as input and reasons for no picture are its values.
    `SharedModuleImportsTests` has both.

## Consequences

- The Mac's viewer and the iPhone's behave alike and are tested once, without a screen.
- The Mac app needs views of its own on top. Nothing links the module there yet.
- Without the pixels the app can't take a picture of the video. A machine's still picture comes from the Mac.
- After a stall the person repeats what they typed. Sending it later could reach another window.
- A silent view costs a ping every two seconds.
- A person who only watches sees after about five seconds that the picture is old, and one who types after three.

## Alternatives

- **A viewer in each app.** The rules for input would be written twice, and they are what keeps input from going where
  nobody looks.
- **`VTDecompressionSession` with Metal.** It gives the time of each frame, and with it a renderer and a pacing
  of our own to maintain.
- **A web view with the browser's page.** It has no keyboard row, no pointer of its own and no pinned key.
- **Input that waits through a stall.** See above: it would act on a screen that nobody has seen.
