---
status: accepted
date: 2026-12-28
---

# ADR-0298: An Android image is checked against its own verified boot data, and U-Boot is built from a fork

## Context

- An Android machine starts from a zip the person downloads from ci.android.com and hands over. OSMates has no list of
  published builds to check it against.
- The images are signed with Android Verified Boot. The key of Cuttlefish images is AOSP's test key, whose private half
  is in AOSP's source, so anyone can sign with it.
- The zip has no bootloader. Google's U-Boot is in a separate host package ([ADR-0296](0296-android-boots-through-u-boot-on-the-engine.md)).

## Decision

1. **A child of `osmatesd` reads the zip**, `osmatesd --read-android-image`, through its descriptor with `pread` alone,
   as a Windows ISO is read ([ADR-0115](0115-windows-installation-media-and-regional-settings.md)). It checks first and
   writes only when asked, into a folder that goes away unless the image is accepted.
2. **What is accepted**: every image of the system disk is there; the root metadata and each part it chains to are
   signed with AOSP's test key, with verification on; every hash matches; every partition in `super` has a hashtree
   descriptor; the parts name one build of `aosp_cf_arm64_only_phone`, `userdebug`; and its Android version is one
   OSMates knows. The boot data has no API level, so 17 is mapped to 37. `userdata.img` is not used.
3. **`super` is not walked.** The zip's checksum and the sparse format's own sizes are checked. Its hashtrees are the
   guest's to check, on each read.
4. **The words are "Matches its own verified boot data."** Never that the file came from Google, which the key can't
   show.
5. **OSMates builds U-Boot** from a fork of AOSP's `platform/external/u-boot`, at the commit in Google's host package,
   and carries it as a file of its own under GPL-2.0-only with its source beside each release
   ([U-Boot](../../ThirdParty/u-boot/README.md), [ADR-0087](0087-open-source-notices-and-sbom.md) point 5).

## Consequences

- An image changed and signed again with the test key passes. The guest then runs what the person handed over, as with
  any disk image.
- A new Android version needs a line in `AndroidImage.apiLevels`.
- The fork must follow the commit of newer host packages when an image needs it.

## Alternatives

- U-Boot's own release. v2026.10 lacks the boot command with verified boot and boot configuration, and the signed
  environment on a second disk.
- Google's binary from the host package. The person would download a second archive of which one file is used, and a
  release that carried it would still owe its source.
