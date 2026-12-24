---
status: proposed
date: 2026-12-24
---

# ADR-0277: Widgets show the app's last news, the Watch has keys of its own, and recordings are only looked at

## Context

- Anybody can read a locked screen, a Watch at rest and a Home Screen. A question's words can hold paths and an agent's
  text.
- The system starts a widget's process for moments and gives it few reloads a day. A connection to a Mac needs the TLS
  key, a search over its addresses and seconds.
- An Apple Watch is away from its iPhone at times. It has a Secure Enclave, but neither Face ID nor Touch ID, and its
  passcode is asked for when it is put on. watchOS fails every connection an ordinary app makes with Network framework
  (TN3135).
- `osmatesd` keeps a recording as an index, casts, trees, pictures and videos, with a SHA-256 for each file.
- AVFoundation loads a URL by itself and can't show a client certificate.

## Decision

1. **A widget asks no Mac.** The app writes a `Glance` into the app group: Macs, machines, their states, the agents that
   use them, and the open questions as an agent, a machine and an end. A question's title, summary and paths aren't in the
   file. The app writes when something shown changed, and a new time at most once a minute. The notification extension
   adds and removes the question it was started for.
2. **A widget says when, never "now".** Each has the time of the last read. An agent's use of a machine is left out 15
   minutes after that, and a question once its time is up, by timeline entries made in advance. Names are
   `privacySensitive`, so a locked screen that hides them keeps the counts.
3. **Two widgets.** Machines is small to extra large and rectangular on the Lock Screen, for all Macs or one that the
   person chooses by an App Intent. Questions is small, medium and all three of the Lock Screen. Neither has a button: an
   answer needs the whole question.
4. **A widget's link is no way in from outside.** `osmates-widget` is no registered scheme, so only the system hands it
   to the app, and it only opens a page.
5. **The Watch app comes with the iPhone app and connects by itself.** It makes a TLS, an answer and a sealing key in its
   own Secure Enclave, and no confirmation key. Its public keys go to the iPhone, and the list of its Macs comes back, as
   WatchConnectivity's application contexts. The person turns each Mac on in Settings > Apple Watch on the iPhone and
   confirms it there. A connected Mac's own list of Watches counts, so a Watch removed on the Mac goes from the iPhone's
   list too. A Watch whose app was installed anew has new keys and starts without a Mac.
6. **The Watch allows only what the quick Allow gives**, a machine without shared folders for the session, and only on
   the wrist and unlocked: its answer key can't be used before. It shows the whole question first: the title and one
   detail. The answers come at the end. Don't Allow is the first and the one a double tap presses. Without a quick Allow
   it says that an Allow is given on the iPhone or the Mac.
7. **The Watch has no iCloud of its own.** The system brings the iPhone's notifications to it. An answer goes over the
   Watch's own connection or not at all, and the page says when it didn't.
8. **Complications follow the background refresh.** Every 20 minutes at the earliest the Watch app connects for up to 12
   seconds and writes its own `Glance`.
9. **A device looks at a recording and does nothing else to it.** The app has no export, share or AirPlay of one:
   exporting is a Pro feature of the Mac ([ADR-0164](0164-free-pro-and-team-editions.md)), and the contract has no operation
   for it. Turning recording on stays on the Mac.
10. **`osmatesd` checks a file before it serves it.** It compares each picture and each video, whole, with the index once,
    then gives pieces of up to 1 MiB, and asks before each whether the device is still paired. Casts, trees and a video
    that is still written are never served.
11. **The system's player, fed by the app's connection.** `AVPlayerViewController` gets its bytes from a resource loader
    that asks the Mac for ranges of 1 to 8 MiB, since each is a line in the audit trail. A session has a video for each
    time the agent had the machine. The player goes to the one that shows the chosen step, and on to the next at a
    video's end. A step no video shows has its picture instead.
12. **The app words what it knows by its code.** A problem's code picks the app's own sentence, and the app doesn't
    compile while a code of the contract has none. A code of a newer Mac, and one that stands for many causes such as
    `internalError`, show the Mac's English under it, since nothing else says what is wrong. Why a recording ended is a
    code alone, and the app says nothing for one it doesn't know.
13. **The app group goes with the signing.** `OSMATES_MOBILE_ICLOUD` fills in the group's name in the entitlements and in
    `Info.plist`. Without it widgets and complications say that OSMates has to be opened.

## Consequences

- A widget is as old as the app's last run or notification. It says so.
- A Watch reaches a Mac only where the Watch or its iPhone does. A Mac behind a VPN needs one that carries the Watch's
  traffic.
- Every question of an iPhone reaches its Watch as the iPhone's notification, also for a Mac that isn't on for the Watch.
- Widgets, complications and the notifications can be tried only in a signed build.
- The bundle IDs `com.osmates.OSMates.Mobile.Widgets`, `.Watch` and `.Watch.Complications` can't be renamed once people
  have the app.

## Alternatives

- **A widget that asks the Mac.** It would need the TLS key in a second process, and a Mac that sleeps makes it wait.
- **The iPhone as the Watch's way to the Mac.** The Watch would do nothing without its iPhone, and the Mac's audit trail
  couldn't tell the two apart.
- **A confirmation with the Watch's passcode or wrist detection.** It proves that the Watch is on somebody's wrist, not
  that this person agreed to this question.
- **The whole video downloaded first.** It makes a person wait for all of it who may want one step.
- **A player of our own.** It would have to do again what the system's does for captions, speed, keyboards and VoiceOver.
