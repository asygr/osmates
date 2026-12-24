---
status: proposed
date: 2026-12-24
---

# ADR-0273: `osmatesd` signs an agent's questions, judges a device's answers, and owns the iCloud container

## Context

- [ADR-0077](0077-agent-permissions-approvals-and-leases.md)'s questions wait on the Mac, where only a
  person there or in a signed-in browser answers. A phone must be able to, also when it can't reach the Mac.
- The [remote protocol](../remote-protocol.md#9-questions-and-answers) has the tokens. Whoever has the person's Apple
  Account can read, write and delete in their iCloud, a removed device too.
- What a question is about can change while it waits, as when the machine gets a shared folder. An Allow must count for
  what the person read.
- `osmates-remoted` reads what comes from the network. `osmatesd` keeps the grants, the Mac's keys and the trail.

## Decision

1. **`AgentAccess` stays the one place that asks and takes the first answer**, whoever gives it. A device's answer goes
   through the same method as the app's, and the closing keeps who it was.
2. **`QuestionLedger` in Domain holds the questions as devices have them.** A question whose words change closes as
   `replaced`, and one with a new ID comes. Each device gets one signed token for a question, kept until the question is
   forgotten, and an answer must name that token's SHA-256.
3. **One judge for both ways.** `osmatesd` opens the token with the Mac's sealing key and checks the device, the key,
   the claims, the time and the offer. The helper and iCloud only carry it. An Allow beyond `quickAllow` counts with the
   confirmation key alone, and any Allow of a browser with its passkey.
4. **The trail's line comes first**, as for each request. An answer whose line can't be written isn't taken, and the one
   in iCloud stays to be read again.
5. **`osmatesd` owns the container `iCloud.com.osmates.OSMates`.** It has the questions, runs without the app, and has
   a bundle that takes a profile. The helper would need the questions, the keys' use and an entitlement that reads the
   person's iCloud.
6. **CloudKit is behind the port `QuestionCloud`.** The use case has the rules: who gets a copy, when one is closed, what
   is deleted. The adapter is made only in a build whose signature has the container, since CloudKit ends the process
   of any other.
7. **Three record types in one zone, `Questions`**, each with one encrypted field, `sealed`: one JWE for each reader. A
   question's record has the question's ID, a closing's is `closing-<question>` and an answer's
   `answer-<question>-<jti>`. A closing is a record of its own because a new record is what a device is notified of.
8. **`osmatesd` asks iCloud every 3 seconds while a question waits**, and not at all while none does and nothing is left
   to clean or to try again. A push needs an app's delegate, which a launch agent doesn't have. Answers are read before
   anything is written, and a record that fails is tried again by itself, so it holds up no other. When iCloud as a whole
   doesn't answer, or the account isn't ready, everything is tried again within a minute and as soon as the account
   changes. The devices are told meanwhile.
9. **Only a device that asked for notifications, with the Mac's Apple Account, gets a copy, while This Network is on.**
   Turning it off deletes the questions that wait there. A helper that starts again changes nothing, since iCloud
   doesn't need it.
10. **`/mcp` is on the remote API's port, over today's `MCPEndpoint`.** `osmatesd` opens the session for the paired Mac
    and the program its `OSMates-Agent` names, read only, with the gate, the questions and the trail of every other
    session.
11. **64 questions wait at most.** An agent that asks past that is refused.

## Consequences

- Tokens live in memory. After a restart of `osmatesd` its agents are gone too, so it closes the questions it had
  written to iCloud as withdrawn.
- Whoever has the Apple Account can delete a record, take its name first or fill the zone, which costs notifications or
  an answer. They can't read a question or answer one.
- The official build needs the iCloud capability in `osmatesd`'s profile and its entitlements, which changes
  [ADR-0260](0260-one-machine-on-several-macs.md)'s point 21, and the record types deployed to CloudKit's production
  environment. Until then devices answer over the network alone, and are told so.
- The Mac's English words are in every question. A device and the page say a kind they know in the person's language, and
  show the Mac's words for one they don't.

## Alternatives

- **The helper signs and judges.** Code run in it could then allow anything without a device's key.
- **The app owns the container.** An agent asks while the app is closed.
- **One record for each device.** One answer would take as many writes and deletes as there are devices, and iCloud
  would see who answers.
- **A question that changes in place.** An Allow on its way would count for words nobody read.
- **A push service of our own.** It would be a server between the person and their Mac.
