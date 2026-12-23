---
status: proposed
date: 2026-12-23
---

# ADR-0269: The Mac says what a device may do and how far it is, and the device sends each order under one key

## Context

- An iPhone or iPad starts, changes, creates and deletes machines over the remote API
  ([ADR-0262](0262-one-remote-api-from-an-openapi-document.md)). Many of these take minutes, and a device sleeps after
  seconds.
- A phone's connection drops between a request and its answer. The person can't see whether the Mac got it.
- What a machine can do depends on its system, its state, its jobs and the Mac's version. The Mac works that out for its
  own app already.
- The Mac asks for a signature of the device's confirmation key before what can't be undone. That key needs Face ID,
  Touch ID or the passcode, and iOS deletes it when the passcode is turned off.

## Decision

1. **The app has no rules of its own.** A machine's actions, whether each is available, why not and whether it needs a
   confirmation are read from the Mac. The app gives a known action its word, its place and what the person has to know
   first. It leaves out an action it doesn't know, and treats a risk it doesn't know as one to confirm. A part of the Mac
   that isn't among its capabilities has no button. What a revert or an undo saves first, and whether it turns the
   machine off, are the Mac's answers too: the contract has `turnsOff` with a machine's snapshots.
2. **Jobs belong to the Mac.** The keeper of a Mac reads its jobs and creations once it is connected and each one again
   when an event names it. Progress and failures come from there alone, so they are right after the app was closed. A job
   that the Mac forgot didn't fail: the machine is read again. While the Mac is away its pages stay, with the time they
   were read, without the jobs and with nothing to tap that asks the Mac.
3. **An order has one key.** When no answer comes, the keeper sends the order again under its key once the Mac is
   connected again, for a minute after the person asked. After that it says that the Mac didn't answer, and Try Again
   sends the same key. The repeat gets the first answer again, which may be old by then, so a creation is read from the
   Mac's list. Without a connection nothing is sent, and nothing waits for one. A second tap while an order is on
   its way sends nothing, and its sheet stays until the answer is there.
4. **The question comes first, then the proof.** Where the Mac wants a confirmation of something that loses data, the app
   says what is lost, and the Mac's refusal without a signature brings Face ID, Touch ID or the passcode. A change that
   can be turned back has only the second. The snapshot count, the agent's snapshot and what is saved first go back to
   the Mac as the person saw them.
5. **A person who cancels hears nothing.** `EnclaveKeys` asks with `LAContext` before it signs, so that a cancel is told
   from a key that can't be used. The words beside Touch ID and the passcode name what is confirmed.
6. **A device without a key to confirm with gets help.** Without a passcode the app asks for one. With a new passcode it
   makes a new key and asks the Mac through a pairing with the method `again`, where the person clicks Allow.
7. **Settings save themselves.** Changes within a short quiet are one request, with the tag of what was read. The page
   shows a change at once and goes back to the Mac's value when it is refused. When somebody else changed the settings
   meanwhile, the change is sent once more over theirs. A change of the network waits for the changes before it, because
   its tag has to be the last one when the person has confirmed.
8. **The demo's Mac lives.** `FakeContents.pace` gives the fake Mac's jobs their time. It then works out the actions from
   each machine's state and refuses what they refuse. Without a pace a job is done at once, as the contract's tests need.

## Consequences

- A new action of the Mac needs a new version of the app before it has a button.
- The Mac's reasons are in the Mac's language, beside the app's in the device's.
- An order that waits for a connection isn't there any more once iOS ends the app. The list shows what the Mac did.
- The demo asks for the device's own Face ID or passcode, though it signs with a key in memory.

## Alternatives

- **Rules in the app.** They would be wrong with the first Mac of another version, and a button would be there that the
  Mac refuses.
- **Orders kept until the Mac is back.** A machine that shuts down an hour after somebody asked for it is a surprise.
- **`evaluatePolicy` in place of the key.** It proves nothing to the Mac: the app alone would say that the person is
  there.
