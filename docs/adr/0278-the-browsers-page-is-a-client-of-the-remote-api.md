---
status: proposed
date: 2026-12-24
---

# ADR-0278: The browser's page is a client of the remote API, in plain modules, and `osmatesd` decides for its session

## Context

- [ADR-0174](0174-remote-view-and-control.md) gave a browser at the tailnet name a page with requests, a view format and
  an HTTP server of its own. [ADR-0262](0262-one-remote-api-from-an-openapi-document.md) has one API for every device,
  a browser among them.
- Passkeys belong to a name. The page has to stay at `https://<name>:7332`.
- A page can neither send nor see a WebSocket's pings, and has no key to sign with.
- `osmates-remoted` ships as one signed file without resources beside it.

## Decision

1. **`BrowserListener` serves the same `/v1` on port 7332**, by the same router, middleware and generated handlers as the
   devices' port. A `RemoteCaller` is a key or a browser's session, and `OperationRule` says what each may call.
   `BrowserGate` checks the name and the origin first: 421 for another name, 400 for another origin.
2. **`osmatesd` decides for a passkey as for a device.** `RemoteSessions` tells `DeviceAccess` which passkeys may be used,
   so a removal holds from the next request, before the helper has heard of it. A browser needs neither a paired device
   nor the devices' listener.
3. **A risky request is confirmed with the passkey.** `osmatesd` makes the challenge, which is the ticket, for one
   passkey, session, method, target and body, checks the assertion itself, and lets that request through once. A ticket
   has one try.
4. **An answer to a question is JSON with the digest** of the question as the page got it. The Mac takes no signature
   from a browser. It takes the session's word for Don't Allow, and the passkey for every Allow. The page has the
   questions' title, one detail, the durations and two buttons, in its own words for each kind.
5. **The page is plain ES modules** in `Packages/OSMatesRemoteAPI/Browser/app`: no framework, no bundler, no inline script,
   nothing from another host. SwiftPM embeds the files in the program. The policy names `/app/` alone and asks for
   Trusted Types with one policy, the service worker's address.
6. **A page for each address.** Links are links and Back is the browser's. A stream of events stays open only while the
   page is in front, since a session has two.
7. **The screen is the socket of [ADR-0265](0265-the-screens-messages-are-a-format-of-our-own.md)**, with WebCodecs for the
   picture and the sound, a canvas, and an `InputWindow` with the numbers of
   [ADR-0268](0268-one-viewer-module-for-ios-and-macos.md). In place of pings the page goes by Marks, one every 10 s: it
   stalls when one is 3 s late or an input has no answer for 3 s, and ends after 30 s of nothing. While an
   agent has the machine the Mac takes no input, and the page is view only until Take Control.
8. **This page replaces the old one in every build.** Its name, port, cookie, passkeys and Web Push key stay, so nobody
   adds a passkey again. `WebEndpoint`, `WebPages`, `WebScript`, `WebControl`, `WebMachines` and their listener are gone.
   What stays behind the switch of [ADR-0263](0263-the-remote-apis-server.md) is the devices' port alone. The switch-over
   there puts `RemoteAPIListener` at 7331 and takes `DeviceListener` and `ViewRelay` away. It changes nothing here.

## Consequences

- A browser gets each operation the document gives it as soon as the Mac has it, and the document's tests hold for it.
- The page has no clipboard, files, terminal, snapshots or settings of a machine. The API has some of them for a browser.
- What a browser lacks: Firefox on Android has no WebCodecs and shows no screen. Only Chromium lets a page have Command,
  Alt-Tab and Escape, and only in full screen. Safari on an iPhone sends Web Push only to a page on the Home Screen.
- A stall shows after up to 13 s of silence without input, where the app needs 3 s.
- The Release build serves the new page without the old one to fall back on.
- A passkey may belong to a phone or a security key too, no longer to this computer alone.

## Alternatives

- **Both pages, the new one on another port.** A passkey is good for every port of its name, but the cookie, the
  origin's permission for notifications and every saved address aren't.
- **The new page in Debug builds only.** Two servers for one port, and two rules for one passkey, for as long as the
  devices' switch-over takes.
- **A framework and a bundler.** A build step with hundreds of packages for a page of three views, in the program that
  strangers' bytes reach first.
- **Signed answers from the browser**, with a key in IndexedDB. A script that can use the session can use the key.
