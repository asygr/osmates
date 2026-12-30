---
status: accepted
date: 2026-12-28
---

# ADR-0297: Android's own adbd answers the guest tools, over the virtio socket

## Context

- An Android image is signed and takes no other program, so OSMates' guest agent cannot run in it
  ([ADR-0296](0296-android-boots-through-u-boot-on-the-engine.md)).
- A debuggable image runs adbd, which listens on port 5555 of the virtio socket. Its protocol carries many streams over
  one connection: a shell with separate output, error and exit status, file copies, and TCP to the guest's loopback.
- The tools already reach a guest through Application's `GuestAgent` port. Programs, files, elements and forwards there
  have byte offsets, waits and limits that a lost connection must not break.
- What adbd sends is the guest's, and a program in the guest that takes the port can send anything.

## Decision

1. **`OSMatesADB`, which only the worker links, speaks the adb protocol** in version 0x01000001: `CNXN`, `OPEN`, `OKAY`,
   `WRTE`, `CLSE`, and delayed acknowledgements when adbd offers them. It has no keys. An adbd that asks for one is
   refused with that reason.
2. **`AndroidGuest` is the `GuestAgent` port on it.** The worker takes it for a machine whose system is Android. There
   is no build to compare and nothing to update, since adbd comes with the image. Its identity is Android's version and
   the hash of the build's fingerprint.
3. **Everything runs as adb's `shell` user.** OSMates never asks adbd for root and never runs `su`.
4. **Programs run through shell v2**, each in its own session with its process group's ID from its first line. A signal
   goes to that group. A program ends with the connection.
5. **Files go through `dd` at byte offsets**, digests through `sha256sum`, and a file's status through sync's `STA2`, or
   `STAT` without it. Sync's own copies do not fit the port: `RECV` starts at the file's first byte, and adbd deletes
   the file of a `SEND` that ends early.
6. **Elements come from `uiautomator dump`.** Its XML is read within 4 MiB, 10,000 nodes and 256 levels, with no
   external entities. An action is a tap in the middle of the element's bounds, and only what a tap does is offered.
7. **`vm_install_app` and `osmates vm install-app`** send an app's APK files to `cmd package` in one install session,
   closed when it fails. They need the machine's permission and, for an agent, the files' folder, as `vm_push` does.
   Files dropped on the machine's window take the same way: the APK files of one drop are one app, and the others are
   unpacked into Downloads, where a name that is taken gets a number.
8. **The first start sets the time zone and turns Bluetooth off.** Android takes its zone from a phone network, which
   the machine lacks, so it takes the Mac's with `cmd alarm set-timezone`. The machine has no Bluetooth controller, and
   Bluetooth's app crashes every 25 seconds while it looks for one, so `cmd bluetooth_manager disable` turns it off. The
   first connection to a booted guest does both and notes it in Android's settings, so a person's later choice stays.
9. **The clock is set through the alarm service**, for which the shell user has the right, at each new connection and
   after a pause, a snapshot and a sleep of the Mac, as other guests' clocks are. After a restore Android's clock was
   behind by the time the machine was suspended.
10. **Shut Down runs `svc power shutdown`**, Android's own shutdown. On an Android 17 image it kept a setting written
    just before it in five tries of five. `reboot -p`, which goes straight to init, lost it in two of three. Android
    refuses the command until it has started, so before that a process in the guest waits for the start and then
    sends it. The machine's power button does nothing in Android, so a shutdown asked for before adbd answers waits
    for adbd. The engine cuts the power only after the machine's grace, also when Android never finishes starting.
11. **Android's buttons are keys** of the virtio keyboard: `android-back`, `android-home`, `android-recents`,
    `android-volume-up`, `android-volume-down` and `android-power` are `KEY_BACK`, `KEY_HOMEPAGE`, `KEY_APPSELECT`,
    `KEY_VOLUMEUP`, `KEY_VOLUMEDOWN` and `KEY_POWER`, which Android's generic key layout maps. They go in order with
    other input and need no adbd. Another machine's keyboard refuses them. The window's toolbar presses each for a
    moment, so Power turns the screen off and on and never opens Android's power menu.
12. **The rest answers that Android has no such feature**: the clipboard, which the image's SELinux policy keeps from
    the shell, shared folders, the disk's growth, accounts and desktop sessions.
    `GuestOperatingSystem.answersRequests` tells a system with something to answer from FreeBSD, and `hasGuestAgent`
    stays about OSMates' own agent.
13. **The network check of ADR-0078 uses the shell's tools.** `nc -z` connects to the Mac's name servers. Nothing in the
    image names Android's own servers or asks one, so `ping` has Android's resolver look up `a.root-servers.net`, and
    the line with the address it found is the answer. An echo reply isn't needed: the Mac's stealth mode drops it.

## Consequences

- Commands, files, elements, forwards, the watchdog and the clock work on an unmodified image.
- A user build of Android has no adbd without a key, so these tools work on development images only.
- A forward reaches what listens on the guest's loopback or on every address, over TCP alone.
- Another program using UI Automation in the guest makes an elements read fail while it runs.

## Alternatives

- An agent as an app in the image. It needs a signed system image of OSMates' own for anything beyond an app's rights.
- Google's `adb` on the Mac. It is a server on a TCP port that any local program can use, with a key in the
  person's home.
- Port 5555 over the machine's network. The filter drops it, since adbd asks for no key there.
