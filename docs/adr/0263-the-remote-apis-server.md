---
status: accepted
date: 2026-12-23
---

# ADR-0263: The remote API's server is Hummingbird's HTTP on Network.framework, behind OSMates' own accept

## Context

- [ADR-0262](0262-one-remote-api-from-an-openapi-document.md) gives the Mac a generated server interface, which needs an
  HTTP server under it.
- A machine is untrusted, and its guest reaches the Mac's addresses: its network puts the Mac on a bridge. So a machine's
  connection has to be closed before TLS, by the addresses, scope and interface of the accepted connection. `NWListener`
  has them.
- A phone's key has to be known in the handshake: a stranger stays out, and a removed device gets in to read why.
- Security makes no certificate, and TLS here needs one. Keychain groups, the data protection keychain and the Secure
  Enclave need a provisioning profile, which a build from source has none of. The file-based keychain asks the person
  when a program that didn't make a key uses it.
- [`osmates-remoted`](../architecture.md#osmatesremote) has SwiftNIO on Network.framework already
  ([ADR-0150](0150-local-mcp-over-authenticated-http.md)).

## Decision

1. **Hummingbird reads HTTP and routes**, with swift-openapi-hummingbird under the generated handlers. Its traits are off.
2. **OSMates accepts.** `RemoteAPIListener` makes the `NWListener`, and each connection's requests go to Hummingbird's
   `HTTP1Channel`, which is public. Hummingbird's own server binds an address itself and has no place for a
   check on an accepted connection. It also waits for idle clients when it stops, which this one doesn't.
3. **The filter runs first**, on the connection before it starts. A refused one gets no byte.
   - It refuses a peer in a machine network's ranges, on such a network's interface or from a link-local address scoped
     to one, and a loopback address reached from anywhere but loopback. A connection without a path is refused too.
   - A machine network's interface has an address in a range that `osmatesd` named. vmnet's default network has none, so
     it is known by its form: no service of the Mac, neither loopback nor point-to-point, with the first address of a
     /24 in 192.168/16. No other interface is refused by its type, so the person's VPN connects.
   - A machine that joins a new network waits, while This Network is on, until the helper has asked for the state after
     the one that names that network. Without that within 10 seconds the start fails, and the next one tries again.
4. **The handshake decides who gets in**, by the rules of [the remote protocol](../remote-protocol.md) section 3.
   Resumption and tickets are off, since a resumed session shows the verify block no certificate. After the handshake
   each request is checked against its operation's rule.
5. **A connection is in its handshake until its key is known.** Handshakes have places of their own, and the oldest
   makes room: a phone opens several connections at once, and shares its address with others behind a router. Unknown
   and removed keys have few places after it.
6. **`osmatesd` keeps the keys of the last 256 devices removed** in `paired-devices.json`, and the helper gets them with its
   state. Pairing again takes a key out, and a new device key of the Mac empties the list.
7. **Port 7331 on every interface, while This Network is on.** Bonjour announces it as `_osmates._tcp` with `v=2`, under
   the computer name macOS announces anyway. A port that another program holds stops this listener alone.
   Without Local Network access a browse fails where an announcement says nothing, so the helper browses its own service
   and reports a refusal, which Settings > Remote and `osmates remote status` show. The port still takes connections.
8. **The Mac's TLS key is the helper's keychain item**: a P-256 key and a certificate that signs itself, which
   swift-certificates writes, in the login keychain with the helper on their access lists. A shared one would need a
   profile. So the key isn't bound to the hardware.
   - The helper turns the keychain's dialogs off for its process and signs once before it serves. A build with another
     signature, or a locked keychain, then stops This Network with the reason. Allow… reads the key once with the
     dialogs on. New Device Key… makes another, which drops every pairing. No key is made by itself in place of one that
     devices pin.
   - The keychain's search for an identity ignores its label, and its delete ignores the query. The helper reads each
     item with its attributes, keeps those that are its own by label, tag and signature, and deletes only by reference.
9. **An operation that isn't written answers 404 `noSuchOperation`**, from a default generated for each.
10. **What is pinned and not linked has no notice.** SwiftPM pins every package Hummingbird's manifest names, HTTP/2,
    BoringSSL's TLS and an HTTP client among them. `ComponentManifestTests` lists them, and `make release` checks that
    `osmates-remoted` carries none and that no other program carries Hummingbird. The app, the worker and `osmates` carry
    no swift-certificates either, whose cryptography builds BoringSSL.

## Consequences

- Twelve components ship in `osmates-remoted` for it, ten of them new.
- Under HTTP/1.1 a connection answers one request at a time, but work with an Idempotency-Key goes on after its
  connection drops, so the 16 requests under way of a device are counted.
- After an answer that ends a connection, such as 413 and 431, what the client still sends is dropped for a second
  before the close. Closing at once can reset the connection before the client read the answer.
- A WebSocket's upgrade comes before Hummingbird, in a pipeline of OSMates' own with NIO's handlers
  ([ADR-0267](0267-the-macs-end-of-a-machines-screen.md)).
- The Mac has to be logged in, awake and on the network.
- A build from source asks for the keychain once after each rebuild, and the pairings stay.

## Alternatives

- **The generated handlers on a listener of SwiftNIO's.** It has no HTTP beyond an upgrade: bodies, streams, keep-alive
  and limits would be written by hand.
- **Hummingbird's own server with its TLS.** That is BoringSSL's, which can't use a key that stays in the keychain, and
  its accept has no hook before TLS.
- **Admission for each request alone**, with 401. A stranger would then reach the HTTP parser at any time.
- **A filter by the type of the interface.** It would close the person's VPN.
- **A new key by itself when the old one is refused.** The person would find each pairing broken without being asked.
