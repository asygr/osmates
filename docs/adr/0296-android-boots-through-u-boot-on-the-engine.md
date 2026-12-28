---
status: accepted
date: 2026-12-28
---

# ADR-0296: Android boots through its own U-Boot on the engine, with Cuttlefish's devices

## Context

- The Android Open Source Project publishes Cuttlefish images for arm64, a phone made to run in a virtual machine. Its
  drivers are virtio's, and its host side is open source.
- The image starts as a phone does. The bootloader reads slot and recovery messages from `misc`, checks the partitions
  against `vbmeta`, joins the kernel of `boot` with the ramdisks of `init_boot` and `vendor_boot`, and passes
  `androidboot.*` properties in bootconfig.
- The image has partitions for a phone's flash but no disk. Cuttlefish's host makes the disks, the `bootconfig`
  partition and the bootloader's environment.
- Services in the image wait for the host at fixed ports of a virtio console. A port with nobody behind it is
  enough for most. The OEM lock and the sensors need an answer, or the system server never starts.

## Decision

1. **U-Boot is the firmware**, in the engine's code flash, as Cuttlefish starts by default. It does verified boot,
   slots, recovery and bootconfig, so the engine has no Android loader of its own and no file of the image changes.
2. **Three disks**, sparse GPT files on virtio block devices (VIRTIO 1.3, 5.2), as Cuttlefish's are. `system` holds the
   image's partitions and `misc`, and an update replaces it. `instance` holds what the host writes for one machine: the
   bootloader's environment, the `bootconfig` partition with its own signed `vbmeta`, and `frp`. `data` holds
   `metadata` and `userdata`, blank at first, which Android formats at its first start.
3. **One console with 20 ports**, in Cuttlefish's order, with `VIRTIO_CONSOLE_F_MULTIPORT` (5.3). A port nobody reads
   drops its bytes. The console serves its queues from FEATURES_OK on when it has several ports, since U-Boot's driver
   uses the control queues before DRIVER_OK.
4. **The host answers two services**, in the framing of Cuttlefish's `transport/channel.h`: the OEM lock, which starts
   locked and is saved with the machine's memory, and the sensors of a phone at rest, as in its `sensors_simulator`.
   All eight report every second. Cuttlefish leaves out proximity, and without it the lock screen takes every touch for
   one in a pocket.
5. **Keys and pictures stay in the guest.** KeyMint and Gatekeeper are the image's own software versions, and
   SwiftShader draws. They are for development, not a hardware-backed key store. The modem's and the Thread radio's
   services are off by `androidboot.vendor.apex`, since their host sides are missing and they restart for ever.
6. **`GuestOperatingSystem.android`** runs on the engine alone and has no guest agent. It gets the virtio socket,
   console, entropy and balloon devices of a Linux guest, and the touchscreens, keyboard and sound of
   [ADR-0295](0295-touch-keyboard-and-sound-over-virtio.md).
7. **The network card is the guest's third.** The image renames `eth0` for a modem, and its connectivity overlay marks
   the network of `eth1` as restricted, so no app may use it. Two cards whose links are down come first. Android then
   takes `eth2` as Ethernet by itself, and there is no Wi-Fi network to join.
8. **adbd is not on the network.** The image's adbd takes TCP 5555 and asks for no key, so the worker's filter drops
   every segment to that port, over IPv4 and IPv6, whatever the machine's network access is. OSMates reaches adbd over
   the virtio socket.
9. **One constant offers it.** `GuestOperatingSystem.offersAndroid` is on since 0.11.0, when the machine's window was
   done. No setting, environment variable or defaults key changes it. Off, New Machine, the commands' help, MCP's tools
   and guide and `docs/reference` don't name Android, and a request for an Android image, update or app is refused as an
   unknown one is, by `osmatesd` too. Tests hold both sides. The remote API and a Mac's report to its team have no word
   for Android, so they name no system for it or leave the machine out. Usage statistics count it as `android`
   ([ADR-0126](0126-optional-crash-reports-and-usage-statistics.md)).
10. **A place that stays put, off by default.** The GNSS service writes `CMD_GET_LOCATION` on `/dev/gnss1`, and the
    host answers with one line, as AOSP's `FixLocationParser` reads it. The machine's setting holds the place, and a
    change reaches the guest at once. Agents can't change it, their audit records don't name it, and clones, images and
    checkpoints leave it out. The Mac's own location is not used: it needs the location entitlement and a usage text in
    the worker, and the person's yes.
11. **The camera is a virtio-media device**, device ID 48, whose commands are V4L2's ioctls
    ([the protocol](https://github.com/chromeos/virtio-media)). The image's camera service takes its cameras from that
    device alone and passes over a USB one. It is written from the protocol's document and header, and does what that
    service needs: one stream of Motion JPEG, at the sizes and rates of
    [ADR-0198](0198-usb-camera-on-the-engine.md), in eight buffers behind a BAR. Its frames, the setting and the rule
    for agents are ADR-0198's too.
12. **A run has the camera's device only when it starts with the camera on**, which is not the default. The image's
    camera service can stop Android's start when it finds a camera (see Consequences), and a camera that came later
    would run into the same fault. Turned on, the camera is there from the next start. Turned off, the picture is black
    and the Mac's camera closed at once, and the device goes at the next start. Saved memory records whether its run had
    the device, and restores with the same devices whatever the setting says by then.
13. **The 2D GPU takes blob resources in the guest's memory**, on Android machines alone
    (`VIRTIO_GPU_F_RESOURCE_BLOB`; VIRTIO 1.3, 5.7.6.8). Android's composer writes RGBA. Linux tells the GPU that every
    plain resource is BGRX, so red and blue came out swapped. For a blob, `SET_SCANOUT_BLOB` names the framebuffer's
    own format. The device copies what a scanout shows from the guest's pages at each flush. A blob that no scanout
    shows takes none of the Mac's memory.

14. **The picture is upright when an app turns the screen.** The scanout keeps its size, with the picture on its side.
    The image's `CuttlefishService` tells its host with a line on the kernel's console: `GceEventReporter:
    VIRTUAL_DEVICE_SCREEN_CHANGED`, with the size, the density and the rotation. The engine takes that form alone, with
    the scanout's own sides, and turns the picture and the points on it. So the window, the screenshots, the recordings,
    the remote views, the elements and the clicks have one size and one set of coordinates. A turn starts a new epoch of
    frames ([ADR-0108](0108-input-coordinates-reference-display-frames.md)). It lifts every finger first, and what is left of
    the input fails. The line comes only with a change, so adbd is asked once Android has started and after a restore;
    without an answer the screen stays as it was. The engine takes the guest's latest turn, at most every half second.
    The machine's display setting stays, and the window keeps about its area.

## Consequences

- The published image boots to its home screen unchanged, with verified boot green and SELinux enforcing, and it
  suspends and restores.
- There is no shared clipboard. Android's own monitor for emulators runs with `androidboot.qemu=1`, but the image's
  SELinux policy denies it a virtio socket, and it tries again ten times a second.
- Bluetooth has no controller. Its app stops and starts every 25 seconds until Bluetooth is off, so OSMates turns it off
  once ([ADR-0297](0297-androids-adbd-is-the-guest-channel.md)).
- The display's size and density are in the guest's boot data, so a change waits for the next start. A phone is
  1080x2400 at 420 pixels per inch and a tablet 2560x1600 at 320. The machine's window keeps the display's shape.
- An app that asks for landscape on a phone turns its picture in about 0.7 seconds: Android tells of it 0.5 seconds
  after it has drawn it. Until then the picture lies on its side.
- The window has no button that turns the screen. A phone's home screen doesn't follow one, and the tablet size is wide
  already.
- Turning location off stops new places, and Android keeps the last one until it restarts. A guest started without a
  place makes one up: its GNSS service reports 37.422, -122.084, in Mountain View, California (`MockLocation.cpp`). The
  setting's text may only say that the Mac's location is not shared.
- The microphone needs no value of its own in the bootconfig. The image's audio service reads the sound card unless
  `ro.boot.audio.tinyalsa.simulate_input` is set.
- An app sees one camera, on the back. The device's one V4L2 control, `LENS_FACING`, says so, as the service leaves out
  one that says external. An app that asks for a front camera finds none.
- With the camera on, Android's start can hang for about three and a half minutes. The image's camera provider reports
  a new camera to `cameraserver` while it holds a lock, and `cameraserver` at once asks it a question that needs the
  same lock (`addExternalCamera` and `getConcurrentCameraIds`, `ExternalCameraProvider.cpp`). It does so only if
  `cameraserver` arrives before the provider has looked at the camera. Android's watchdog then restarts the system.
- That hang came in 2 of 52 starts with the device there. The engine cannot rule it out. Its 30 answers to the
  provider take 0.2 ms together, and `cameraserver` arrived 6 to 228 ms after the provider started.
  OSMates doesn't restart the machine: Android recovers by itself, the camera is off by default, and a restart could
  cut a slow but healthy start.
- The camera's pictures are at most 640x480, a limit of the image. Its camera service reads
  `/vendor/etc/external_camera_config.xml`, which the image doesn't have, and then takes larger pictures only at
  7.5 frames a second or fewer (`ExternalCameraUtils.cpp`). The device offers what the service keeps, 640x480 and
  640x360 at 30 and 15.
- The same missing file sets the sensor's orientation to 0, and the service asks the device for none. On an upright
  phone the image's own camera app stretches the picture. Apps that reckon with the orientation draw it right.
- A cold start writes the settings disk again and copies `frp` as it is. Seen in a guest: its bytes stay the same over
  a power off, an update and a clone, so factory reset protection is kept and a clone carries it.
- The OEM unlock switch of Developer options lasts as on a phone: Android mirrors it in the last byte of `frp`, which a
  cold start reads. An unlocked bootloader lasts across a suspend, but not across a power off.
- U-Boot is under GPL-2.0, so a release that carries it has to offer its source.

## Alternatives

- The Generic Bootloader on EDK2. It needs Android's own UEFI protocols, which the engine's EDK2 lacks, and the image
  has no such file.
- Loading the kernel directly. It skips verified boot, slots and recovery, and the engine would have to follow every
  change of Android's boot image format.
- The USB camera of ADR-0198. The guest's kernel makes a video node of it, but the image's camera service only takes
  one whose bus is `platform:virtio-media`.
- `androidboot.hardware.hwcomposer.display_framebuffer_format=bgra`. It changes the name of the composer's buffer and
  not the bytes in it, so the colours stay swapped.
- Reading Android's BGRX framebuffers as RGBA in the display. It would swap the colours of whatever does draw BGRX.
- NVMe, as other machines have. Cuttlefish gives the image virtio block devices, so nothing tests it with NVMe.
