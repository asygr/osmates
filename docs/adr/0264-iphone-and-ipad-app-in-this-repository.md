---
status: proposed
date: 2026-12-23
---

# ADR-0264: The iPhone and iPad app is a target of this project, over a package a Watch app can share

## Context

- An iPhone and an iPad show and use the machines of a person's Macs over the remote API
  ([ADR-0262](0262-one-remote-api-from-an-openapi-document.md)).
- A notification extension, and later an Apple Watch app and widgets, need the same connection, keys and list of Macs.
- The Mac's modules use AppKit, XPC and Virtualization, so none of them builds for iOS.
- The device's key is the only proof the Mac asks for. Whoever copies it is the device.
- App Review and people without a Mac at hand have to see the app work.

## Decision

1. **One project.** `OSMatesMobile` and its UI tests are targets of `OSMates.xcodeproj` with a scheme of their own, for
   iOS and iPadOS 26. The app's `Icon` is the Mac's. The Mac's scheme doesn't build them.
2. **One package under it.** `Packages/OSMatesMobile` builds for iOS and watchOS 26, and for macOS for `swift test`
   alone. It depends on `Packages/OSMatesRemoteAPI` and on no module of the Mac. Its layers are the Mac's: Domain,
   Application with the ports, the adapters `OSMatesMobileDevice`, `OSMatesMobileQuestions`, `OSMatesMobileClient` and
   `OSMatesMobileDemo`, and Presentation with the models. No module imports SwiftUI or UIKit. The views, their words and
   `Composition`, the one place that knows the adapters, are in the app target.
3. **Keys stay in the Secure Enclave.** `EnclaveKeys` makes four P-256 keys for the first Mac: TLS, answers, sealing and
   confirmations. The first three work after the first unlock, the last asks for Face ID, Touch ID or the passcode each
   time ([ADR-0269](0269-devices-orders-and-jobs.md)). Every connection to a paired Mac can sign with it, so a Mac may
   ask for a confirmation where it didn't before. The notification extension can use the sealing key alone
   ([ADR-0274](0274-questions-and-notifications-on-the-phone.md)). A missing key is an error the person sees, never a
   new key behind their back. Tests use `MemoryKeys`, which reaches no keychain.
4. **The Mac's key is pinned.** `URLSession` over TLS 1.3 with this device's certificate takes the key from the QR code
   or from the pairing whose digits the person compared, and nothing else. Every address of a Mac is tried at once and
   the first right key wins. Names are looked up before `URLSession` sees them, as App Transport Security lets IP
   addresses through and only some names.
5. **Both sides say yes after a typed address.** A code brings the Mac's key, so the Mac's Allow is enough. An address
   brings nothing, so the person here says too that both show the same six digits.
6. **One keeper for each Mac.** It connects while the app is in front, follows the events from the last one it saw, and
   reads the list again when they say so. It tries again after 2 s, then twice as long each time, up to a minute, and at
   once on a new network, on return to the app and when the person asks. What it read before counts as old, and is shown
   with its time, until it is read over the new connection. A Mac that says the device is removed ends it.
   Three connections in a row that end right after the Mac's key say that it may be.
7. **The demo is the fake Mac.** The app's own client talks to `OSMatesFakeMac` in the app's process, so the demo can't
   show what the contract lacks.
8. **Licenses come from `ThirdParty`.** The usage `linkedIntoMobileApp` puts a component's notices on the app's Licenses
   page. The Mac app's SBOM leaves out what only the iPhone and iPad app links
   ([ADR-0087](0087-open-source-notices-and-sbom.md)).
9. **The window's width decides the navigation.** A compact width has a tab bar, a regular one a single sidebar with the
   app's other places above the machines of each Mac. The device's kind doesn't matter: a narrow iPad window has tabs, a
   large iPhone on its side the sidebar.
10. **The sidebar's chosen row is a darker system blue.** White words on the system's own fill have a contrast of 3.9 in
    light mode and 2.7 in dark mode. The tint is the system blue of light mode with more contrast, darkened further in
    dark mode with more contrast, which gives 4.5 or more everywhere. A later iOS that changes its fill needs another
    look.

## Consequences

- One change of the contract, the Mac and the app is one pull request, and CI builds all of it.
- The Mac's Dependabot updates don't reach the package's manifest. `ComponentManifestTests` fails until its versions
  are the project's.
- The app links swift-certificates for one self-signed certificate, and with it Swift Crypto's BoringSSL. The App
  Store's questions about encryption have to count that.
- A device whose keys are gone has to remove its Macs and add them again. A backup restored on another device has no
  Macs.
- The simulator has no camera and no Local Network question, so a real iPhone has to check the scanner and that state.
- A link-local IPv6 address needs the interface in its name, which a URL can't hold, so those are skipped.

## Alternatives

- **A repository of its own.** The contract, the fake Mac and the notices would need releases of their own, and a
  change on both sides two pull requests in the right order.
- **The app's code in OSMatesKit.** Every iOS build would load a manifest with the Mac's frameworks and pins.
- **Network framework in place of `URLSession`.** It reads the local network's state itself, but the generated client,
  background transfers and HTTP come with `URLSession`.
- **`TabView` with its own sidebar.** Each Mac becomes a tab of the bar, which comes back over the title when the
  sidebar is hidden, and a Mac's notice with its button can't stand among the machines.
- **Keys in the keychain as data.** They would be in backups and could move to another device.
