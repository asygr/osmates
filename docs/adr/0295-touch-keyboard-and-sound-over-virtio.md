---
status: accepted
date: 2026-12-28
---

# ADR-0295: Touchscreens, a keyboard and sound over virtio, for machines that take no USB ones

## Context

- An Android machine needs a touchscreen, and its system image has drivers for virtio input and virtio sound. The
  engine's keyboard, tablet, mouse and audio device are USB devices ([ADR-0099](0099-engine-uses-usb-audio.md),
  [ADR-0113](0113-precise-scrolling-and-relative-pointer-capture.md)), and none of them is a touchscreen.
- VIRTIO 1.3 defines both devices: input in 5.8, whose events are Linux's evdev events, and sound in 5.14.
- Linux's `virtio_input` takes every name, bit and axis range once, as it probes. It has no way to learn of a new
  range.
- Android sets a touchscreen up from an input device configuration file it finds by the device's name, or from the
  properties. With `INPUT_PROP_DIRECT` and no file the screen belongs to the default display. The image's own files for
  such names tie a touchscreen to a display by an ID made from another EDID manufacturer than OSMates'.
- Linux's `virtio_snd` makes an input device with headset switches for each jack. It finds a period's end by the place
  of a returned buffer in its ring, so a ring that came back whole looks like one that never moved.

## Decision

1. **Off by default.** `GuestOperatingSystem.takesVirtioInputAndSound` decides, an exhaustive switch in which macOS,
   Windows, Linux and FreeBSD answer no. Their devices and slots stay as they were. A system that answers yes gets one
   touchscreen for each display, a keyboard and a sound device, and no USB keyboard, tablet, mouse or audio device.
   They take the slots after the entropy device's, before the balloon's.
2. **Input is state, not a log.** A device keeps what the guest was told and what is so now, and an update is the
   difference, whole, with its `SYN_REPORT`. Past 512 waiting events no update is made until the guest reads; the next
   one then tells the newest state. A finger or key that went up is never lost, and a guest that reads nothing costs
   bounded memory.
3. **Touchscreens speak protocol B.** Ten slots with tracking IDs, `INPUT_PROP_DIRECT`, and `ABS_X`, `ABS_Y` and
   `BTN_TOUCH` for the first finger. A range is the display's size when a driver first reads one, and stays until a
   reset. Places on a display that changed size since are scaled to it. The name is `OSMates Touchscreen 1` and on, so
   none of the image's files applies.
4. **The Mac's pointer is one finger.** A click is a tap, a drag a finger that moves, a right click a long press, and
   a wheel or an agent's scroll a swipe. The other buttons are refused with a message. In the window a trackpad's
   scroll, pinch and rotation are two fingers, which lift and start over where they would leave the display.
   Momentum is the guest's own. Android draws no pointer, so the window keeps the Mac's arrow over the picture, and a
   remote view is told that its pictures have none and shows its own.
5. **Nothing stays down.** Every finger and key goes up when the window resigns key, the machine pauses or an action is
   cancelled. A reset forgets them. A saved state holds what the guest was told, and resuming lifts it.
6. **Sound has one stream each way.** Signed 16-bit frames, mono or stereo, seven rates from 8 to 48 kHz, converted by
   `AVAudioConverter` to and from `MachineSound`, which the USB audio device uses too. Consent, mute and the closing of
   the microphone are the same: without the permission capture is silence and the Mac's microphone stays closed. There
   are no jacks and no control elements, and the device sends no event.
7. **Buffers return at the Mac's pace.** A packet moves each millisecond of the guest's time, as many frames as the
   Mac's output asks for. The last buffer of a ring stays up to a second when no other follows it. A service up to
   20 ms late makes the time up; the rest is lost.
8. **Saved state.** Both devices hold their buffers by the head of each chain, which a restore reads from the ring
   again and refuses when it doesn't describe such a buffer ([ADR-0103](0103-fuzzing-parsers-of-untrusted-data.md)
   point 9).

## Consequences

- `virtio-input` and `virtio-snd` are fuzz targets.
- No guest has run on either device yet: the unit tests play the driver.
- A two-finger scroll tilts the view in a map app instead of moving it.
- A touchscreen of a further display needs the guest to tie it to that display.
- The firmware loses its USB keyboard on such a machine.

## Alternatives

- **A USB touchscreen, and the engine's USB keyboard and audio.** The image already has the virtio drivers, and its
  audio policy is written for the primary card, which virtio sound is.
- **A log of events that drops the oldest.** It can drop a finger up, and the finger stays down.
- **A name the image has a file for.** It ties the touchscreen to a display that doesn't exist.
