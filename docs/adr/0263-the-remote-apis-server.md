---
status: proposed
date: 2026-12-23
---

# ADR-0263: The remote API's server is Hummingbird's HTTP on Network.framework, behind OSMates' own accept

## Context

- [ADR-0262](0262-one-remote-api-from-an-openapi-document.md) gives the Mac a generated server interface, which needs an
  HTTP server under it.
- A machine's connection has to be closed before TLS, by the addresses, scope and interface of the accepted connection
  ([ADR-0151](0151-mac-pairing-and-remote-machine-control.md) point 2). `NWListener` has them.
- A phone's key has to be known in the handshake: a stranger stays out, and a removed device gets in to read why.
- [`osmates-remoted`](../architecture.md#osmatesremote) has SwiftNIO on Network.framework already
  ([ADR-0150](0150-local-mcp-over-authenticated-http.md)).

## Decision

1. **Hummingbird reads HTTP and routes**, with swift-openapi-hummingbird under the generated handlers. Its traits are off.
2. **OSMates accepts.** `RemoteAPIListener` makes the `NWListener`, and each connection's requests go to Hummingbird's
   `HTTP1Channel`, which is public. Hummingbird's own server binds an address itself and has no place for a
   check on an accepted connection. It also waits for idle clients when it stops, which this one doesn't.
3. **The filter runs first**, on the connection before it starts. A refused one gets no byte.
4. **The handshake decides who gets in**, by the rules of [the remote protocol](../remote-protocol.md) section 3.
   Resumption and tickets are off, since a resumed session shows the verify block no certificate. After the handshake
   each request is checked against its operation's rule.
5. **A connection is in its handshake until its key is known.** Handshakes have places of their own, and the oldest
   makes room: a phone opens several connections at once, and shares its address with others behind a router. Unknown
   and removed keys have few places after it.
6. **`osmatesd` keeps the keys of the last 256 devices removed** in `paired-devices.json`, and the helper gets them with its
   state. Pairing again takes a key out, and a new device key of the Mac empties the list.
7. **Debug builds only, on a port of its own.** `OSMATES_REMOTE_TEST_API_PORT` turns it on beside `DeviceListener`.
   `osmatesd` takes a new machine network as closed out only once both listeners have it. It moves to port 7331, with
   Bonjour, when it takes the other's place.
8. **An operation that isn't written answers 404 `noSuchOperation`**, from a default generated for each.
9. **What is pinned and not linked has no notice.** SwiftPM pins every package Hummingbird's manifest names, HTTP/2,
   BoringSSL's TLS and an HTTP client among them. `ComponentManifestTests` lists them, and `make release` checks that
   `osmates-remoted` carries none and that no other program carries Hummingbird.

## Consequences

- Twelve components ship in `osmates-remoted` for it, ten of them new.
- Under HTTP/1.1 a connection answers one request at a time, but work with an Idempotency-Key goes on after its
  connection drops, so the 16 requests under way of a device are counted.
- After an answer that ends a connection, such as 413 and 431, what the client still sends is dropped for a second
  before the close. Closing at once can reset the connection before the client read the answer.
- A WebSocket's upgrade comes before Hummingbird, in a pipeline of OSMates' own with NIO's handlers
  ([ADR-0267](0267-the-macs-end-of-a-machines-screen.md)).

## Alternatives

- **The generated handlers on today's listener.** It has no HTTP beyond an upgrade: bodies, streams, keep-alive and
  limits would be written by hand.
- **Hummingbird's own server with its TLS.** That is BoringSSL's, which can't use a key that stays in the keychain, and
  its accept has no hook before TLS.
- **Admission for each request alone**, with 401. A stranger would then reach the HTTP parser at any time.
