---
status: accepted
date: 2026-12-24
---

# ADR-0279: A Mac is a client of another Mac's remote API through its remote helper, with the iPhone app's client

## Context

- A person has more than one Mac and wants each to show the others' machines, answer their agents' questions and let an
  agent on one drive the machines of another. [ADR-0151](0151-mac-pairing-and-remote-machine-control.md) gave the Macs a
  protocol of their own for that. The remote API does all of it and more
  ([ADR-0262](0262-one-remote-api-from-an-openapi-document.md)), and the iPhone and iPad app has a client for it.
- The key that proves which Mac connects is a keychain item that only `osmates-remoted` can use.
- The app and `osmates` link neither SwiftNIO nor swift-certificates, and the release checks that.
- An answer that allows something and some orders need a second key, which signs only after Touch ID or the password. The
  helper runs without a person, so that key can't be the helper's.
- `osmates mcp --mac` carries a program's lines, which the other Mac serves as HTTP requests.
- A move to another Mac ([ADR-0272](0272-a-move-is-written-down-and-comes-back.md)) goes on while no app is open.

## Decision

1. **One client.** The app, `osmates` and `osmates-remoted` link `OSMatesMobile`'s Domain, Application, Questions and
   Client. `OSMatesMacClient` in OSMatesKit has what only a Mac needs. The keys and the certificate, which
   swift-asn1 writes, moved to `OSMatesMobileKeys`, which only the helper and the iPhone app link.
2. **The helper connects, the app decides.** `osmatesd` keeps the list of known Macs and hands each caller one end of a
   socket. The helper holds the other end, sends the app's requests over TLS with the Mac's key, and gives the answers
   back unread. It sends only paths below `/v1/`, never the fields of a connection, and never `OSMates-Agent`.
   Forgetting a Mac ends every connection to it at once: the app's, its screens and the programs' of
   `osmates mcp --mac`. A new device key ends all of them, and a pairing under way. The other Mac isn't told, and may
   still list this one.
3. **The app signs.** Two P-256 keys in the Secure Enclave, made for the first pairing: one for answers, and one for
   confirmations that asks for Touch ID or the password each time. `osmatesd` keeps their wrapped form, which works in
   this Mac's enclave alone. A Mac without a Secure Enclave can't pair as a client.
4. **Pairing is by six digits on both screens.** The helper runs the same conversation as an iPhone, with the public
   halves of the app's keys. The other Mac shows the digits after Settings > Remote > Pair a Mac… or
   `osmates remote pair`, and its person allows this one in its app
   ([ADR-0266](0266-osmatesd-decides-for-the-remote-api.md) point 7). This Mac shows them after Connect to a Mac… or
   `osmates remote pair --to`, which asks on a terminal, and keeps the other Mac only once its person said here too that
   they match. Pairing again replaces what was kept.
5. **A screen is one more socket.** The app asks for a view, then for its WebSocket's path. The messages go through
   unread. The window shows them with the shared viewer ([ADR-0268](0268-one-viewer-module-for-ios-and-macos.md)).
   Input goes to the machine only after Take Control, as on the iPhone.
6. **A program's lines become requests at `/mcp`.** `osmatesd` finds the program that runs the command by its signature,
   and the helper writes it into `OSMates-Agent`. The session starts read only, and only a person at the other Mac gives
   it more, so `--profile operator` with `--mac` is refused. It binds no clone and opens no file of
   the other Mac.
7. **A cut loses the calls under way.** MCP's Streamable HTTP leaves resuming to the server, and OSMates' has none. Each
   gets an error that says so, and the program may ask again. The session itself goes on over the next connection.
8. **`osmatesd` asks about a move with one dial for each question**: whether the other Mac takes machines, to take this
   one, and how far it is. The answer comes back as the dial's outcome. Nothing stays open between two questions, so a
   restart on either side costs one of them. No connection means that the move waits. A refusal ends it.
9. **Settings > Remote says which Mac may send machines here.** The person picks the other Mac by its name in the store
   both use, because a Mac's name there and its device ID have nothing in common.
10. **A question is shown on this Mac only whole.** One with something this version doesn't know is left to the other
    Mac. So is one from a program whose identity can't be told.
11. **`signIn` takes `isLocked`.** The other Mac types a password only when it knows that the machine asks for one, or
    when the person says that they see the lock screen.
12. **There is no other way between two Macs.** The remote API at port 7331
    ([ADR-0263](0263-the-remote-apis-server.md)) and this client replace the protocol of ADR-0151 in every build. Its
    pairings aren't taken over.

## Consequences

- A change of the contract reaches the iPhone and the Mac through the same code and the same tests.
- The modules are still named after the iPhone app. Renaming them touches every branch in work now, so it comes later.
- The app has two more sockets for each open machine window: one to the helper for requests and one for the screen.
- The helper sees what the app asks of the other Mac. It could already act as this Mac towards it. It can't allow an
  agent anything that needs the confirmation key.
- Macs that were paired before have to pair again once, because the keys and the lists are new.
- A long call of a program ends when the network changes. `osmates mcp --mac` itself ends when this Mac's
  `osmates-remoted` does, as at an update, and the program starts it again.
- A person takes a machine from an agent with Take Control. A click into the window alone no longer does.
- No program looks at a view on its own, so a view between two Macs is checked by hand.

## Alternatives

- **The app connects by itself.** It would need a TLS key of its own, so each program of OSMates would be one more
  device to pair, and a move couldn't go on without the app.
- **A client of the Mac's own.** Addresses, pins, streams, repeats and confirmations would be written twice.
- **Typed requests over XPC instead of a socket.** Every operation of the contract would be a daemon request too, with
  its reply, audit line and tests.
- **Keeping an MCP call's answer for a while.** It needs event IDs and a store for answers on the server, for a case
  where the program can ask again.
