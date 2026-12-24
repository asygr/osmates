---
status: proposed
date: 2026-12-24
---

# ADR-0274: The phone answers a question by one signed token, over the Mac's connection or iCloud

## Context

- An agent waits up to ten minutes for a person. The iPhone is often locked, and away from the Mac's network.
- The project has no server. iCloud's private database can push to the person's own devices, and Apple can't read the
  encrypted fields' content, but whoever holds the account can write any record.
- A notification service extension runs in a process of its own, with about 30 seconds and little memory, and can't ask
  for Face ID.
- An app that calls CloudKit without the entitlement is ended by iOS, and a build without the project's provisioning
  profiles can't have it. iOS has no public way to read a program's own entitlements.
- The bundle ID, the iCloud container and the app group can't be renamed once people have the app.

## Decision

1. **Only what the Mac signed is shown.** `QuestionReader` checks a question's token against the Mac's key and this
   device's ID, by whichever way it came. A question that fails isn't shown. One with a part this version doesn't know can
   be refused here, and allowed only on the Mac.
2. **One answer, two ways.** `QuestionDesk` signs and seals an answer once. The Mac has 5 seconds to take it over its
   connection, then iCloud gets the same bytes. That is only for a Mac that reads this iCloud: the question came from
   there, or the Mac said that it shares the account. An answer that no way took is sent again as the same token, so that
   the Mac counts it once. It is kept on disk until the Mac says how the question ended, and goes to the Mac again on its
   next connection.
3. **The person sees what is known.** An answer in iCloud is "Sent, waiting for your Mac", not "Allowed". When the
   question's time ends without a word from the Mac, the page says that too. This device's clock ends no question: one that
   a connected Mac lists as open can be answered. A closing names a device by its ID alone, so the page says "this
   iPhone", "another device" or "your Mac".
4. **A notification allows only the quick Allow.** Its Allow needs an unlocked device. A question without a quick Allow has
   Don't Allow alone, or Keep when it asks to delete a machine, and a tap opens the page, where the confirmation key
   asks for Face ID, Touch ID or the passcode. The lock screen names the agent, what it wants in the device's language
   and the machine, never a path, an address or an agent's words.
   An answer from a notification has 25 seconds in all. One that doesn't count leaves a notification that says why.
5. **The extension has one key.** The sealing key is a CryptoKit key of the Secure Enclave whose wrapped form is a
   keychain item of the app group `group.com.osmates.OSMates`, as HPKE takes no `SecKey`. The TLS, answer and
   confirmation keys stay with the app. The list of Macs is in the group's folder.
6. **The build says whether it has iCloud.** `OSMATES_MOBILE_ICLOUD` picks the entitlements of the app and the extension
   and writes the container's name into both `Info.plist` files. `BuildFeatures` reads it, and without it nothing touches
   CloudKit, the app group or push. It is `NO` in the repository, and `YES` in the App Store's archive
   ([ADR-0281](0281-app-store-release-of-the-mobile-app.md)).
7. **The bundle IDs are `com.osmates.OSMates.Mobile` and `com.osmates.OSMates.Mobile.Notifications`,** the container
   `iCloud.com.osmates.OSMates`.
8. **A page never opens by itself.** While the app is in front, a new question changes the badge of its place, and over a
   machine's screen shows a label the person can tap or hide. The system's permission is asked for only after the person
   turns notifications on, in Questions or Settings.
9. **On means that iCloud took the subscription.** The app keeps which accounts it subscribed in, so that it can end that
   later, and tries again what failed. While it doesn't know the account it tells the Macs nothing: a moment without
   iCloud turns nothing off.
10. **On a wide window the questions are one column beside the sidebar.** Their rows in the sidebar would move the
    machines under the person's finger each time an agent asks.

## Consequences

- Notifications need the same Apple Account on the Mac and the device, and iCloud on both. The app says which one is
  missing. Questions still show while the app is open.
- A build from this repository has no notifications.
- When the extension fails or runs out of time, iCloud's own line stays: an agent is waiting. It has no buttons.
- An iCloud push for another of the person's devices reaches this one too. It can't be hidden, so it is quiet and says
  whom it is for.
- The container's schema and the form of both subscriptions have to be deployed to Production before a release.

## Alternatives

- **A push server of our own.** It would see who asks whom and when, and has to run for as long as the app does.
- **Silent pushes.** iOS drops them when it likes, and never starts an app the person closed.
- **The answer key in the extension.** It would sign without the person, in a process that reads what anybody with the
  account wrote.
- **Reading the provisioning profile to find the entitlements.** An App Store build has none in it.
