---
status: proposed
date: 2026-12-24
---

# ADR-0272: A move to another Mac is written down step by step, and a machine that doesn't arrive comes back

## Context

- A device tells one Mac to move a machine to another. The machine goes through the store both use
  ([ADR-0260](0260-one-machine-on-several-macs.md)): this Mac parks it, the other takes it. Between the two it is on no
  Mac.
- `osmatesd` can end in between, by an update or a restart of the Mac. Other jobs are forgotten then.
- The other Mac can be asleep, full, or refuse. A person with a phone isn't beside either Mac.
- A Mac that is asked to take a machine downloads and later runs it. Pairing alone says nothing about that.

## Decision

1. **The Mac that has the machine leads the move.** It parks the machine, asks the other Mac to take it, and follows the
   other Mac's job until it ends.
2. **Each step is in `moves.json` before the next begins**: `parking`, `asking`, `arriving`, `takingBack`, with the job's
   ID, the store, the other Mac's job and the Idempotency-Key it was asked with. The next `osmatesd` goes on from there
   under the same job ID. The same key means that the other Mac takes the machine once.
3. **A machine that doesn't arrive comes back.** A refusal, a cancel, or 10 minutes without an answer bring it back to
   the Mac it left, and the job fails with why.
4. **It comes back without force.** The store decides which Mac has the machine. If the other one took it after all, the
   way back is refused and the machine stays there. It is never on two Macs.
5. **If the way back fails too, the machine is parked** and `takeBack` is among its actions, for a person to use later.
6. **A Mac takes machines only from a Mac a person has let send them.** The permission names that Mac's identity in the
   store. An arrival is taken when the store's signed pointer says that this Mac parked the machine last. The Mac that
   took it keeps whose order it was, since its own pointer replaces that one: only the same Mac may ask again, until the
   machine is parked here.
7. **Other Macs are a port, `OtherMacs`**, which the list of Macs this one is paired with answers
   ([ADR-0279](0279-a-mac-is-a-client-of-another.md)). A Mac that is paired with none says nothing of `moves` in its
   capabilities, and offers no machine the action.

## Consequences

- A move survives a restart on either side. The person sees one job from start to end.
- Settings > Remote gives the permission of point 6, for each Mac by its name in the store. Without it a Mac takes no
  arrival.
- While a Mac is away for longer than 10 minutes a move fails, although the Mac might have come back later. Then the
  machine is where it was.
- `moves.json` holds the machine's name, its ID in the store and the other Mac's name. It is in the folder of Remote's
  other files, which only the person's account reads.

## Alternatives

- **The other Mac leads.** It can't park the machine here, so a person would have two orders to give.
- **The device leads.** iOS stops it after seconds, and the machine would stay on no Mac.
- **Leaving the machine parked after a failure.** Safe, but a person far from both Macs then has a machine on neither.
- **Taking it back with force.** Two Macs could both have it, and one of the two would lose its work.
