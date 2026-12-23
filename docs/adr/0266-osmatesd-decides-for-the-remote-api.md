---
status: proposed
date: 2026-12-23
---

# ADR-0266: `osmatesd` decides on every request of the remote API, and the helper carries it

## Context

- Each operation of [the remote API](0262-one-remote-api-from-an-openapi-document.md) has a rule: who may call it,
  whether a person confirms it, whether it takes an Idempotency-Key. Pairing, nonces, kept answers and the audit trail
  need state that outlives a connection.
- `osmates-remoted` reads what comes from the network and is the part most likely to break. `osmatesd` writes the audit
  trail and owns what a device can change.
- `osmatesd` links no network library, and no generated code of the contract.

## Decision

1. **`DeviceAccess` in `osmatesd` holds the state**: devices, the pairing window and its question, nonces, requests under
   way, kept answers. The Mac's keys are its keychain item. The helper has the TLS key alone.
2. **The helper asks with a `DeviceCall`** for each request that changes something, needs a confirmation, has an
   Idempotency-Key or is audited: `begin` before it runs and `end` after. Other reads go on without one.
3. **The rule comes from `OperationRule`**, which the generator writes from the document: the callers, the risk, whether
   it may be sent twice, and whether the audit trail has it. The helper sends what it says with the request. There is no
   second list of operations.
4. **What changes a device or opens a machine's screen needs its admitted request.** `osmatesd` takes a new name, a
   removal, a Watch and a screen once, with the ID that `begin` gave, for that request's operation, device and machine.
   A Watch is a new device without a question at the Mac, so `osmatesd` adds one only from a confirmed request, whatever
   the helper says of the rule.
5. **The body stays in the helper.** `osmatesd` gets its SHA-256, and the signature base the helper worked out.
6. **The devices have a file of their own**, `paired-devices.json`, beside the Macs of today's pairing. A device is its
   TLS key's thumbprint. A kept request is a file named by the hash of its key, so that one answer never rewrites the
   others.
7. **The Mac's window is the app's.** Only the app may open it, answer or remove a device: not the command line, an
   agent or a device. The sheet in Settings shows the question of the device it adds. Any other question opens a window
   of its own or a notification without buttons.
8. **Remote connections of today are untouched.** The section in Settings shows once a listener serves the remote API.

## Consequences

- One more XPC round trip for each request that changes something, on top of the trail's write.
- After a restart of `osmatesd` the helper says again that it serves and who is connected. A confirmation the person had
  not finished is asked for again.
- The helper is trusted to name the right device, the operation's rule and the right signed text, since `osmatesd` sees
  neither TLS nor the body and has no copy of the document. The
  [threat model](../threat-model.md#other-computers-to-osmates-remoted-on-this-network) has what that means.
- The six digits and the QR code's link are written twice, in Domain and in `OSMatesRemoteProtocol`. A test holds them
  against each other.

## Alternatives

- **The helper decides and tells `osmatesd`.** Its restart would lose nonces and keys under way, and its bug would be
  enough to pair a device without anyone's word.
- **`osmatesd` reads the whole request.** Bodies, uploads among them, would cross XPC, and the daemon would parse what
  strangers send.
- **One file with all kept answers.** Each request would write up to 1,000 answers again.
