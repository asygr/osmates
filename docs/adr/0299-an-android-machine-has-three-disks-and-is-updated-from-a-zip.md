---
status: accepted
date: 2026-12-28
---

# ADR-0299: An Android machine has three disks in the bundle's own names, and an update replaces the first

## Context

- Android boots from a disk of the image, a disk of settings the host signs, and a disk of the person's data, in that
  order ([ADR-0296](0296-android-boots-through-u-boot-on-the-engine.md)).
- Snapshots, clones, copies, exports, moves and roaming take a bundle's `disk.img` and the data disks `config.json`
  names ([ADR-0147](0147-importing-machines-and-exporting-disks.md)).
- The image is 8 GiB on disk, and is checked before it is used
  ([ADR-0298](0298-an-android-image-is-checked-against-its-own-boot-data.md)).

## Decision

1. **The bundle's own names.** The image is `disk-2.img`, the settings `disk-3.img`, and the person's data `disk.img`,
   whose size is the machine's disk size. The guest sees them in the order 2, 3, 1. Everything that copies a bundle
   takes all three without knowing Android.
2. **One cache entry for each zip**, `android-sha256-<hex>`, with the system disk made from it. Machines clone it. A
   creation resumes from it without the file.
3. **The worker writes the settings disk at every cold start**, from the machine's spec: serial number, memory and
   density. The same spec gives the same bytes, and only blocks that differ are written. A clone gets its own serial
   number this way. `frp` on that disk is the guest's: its fixed megabyte is copied as it is, and a clone carries it.
   Only its last byte is read, for the OEM unlock switch. The worker also lays out the data disk's partitions while
   that disk is blank. `osmatesd` makes both files empty and links no engine.
4. **`osmates vm update-android` replaces `disk-2.img`** of a machine that is off, after a snapshot. The same build, an
   older version, an older security patch and, with the same patch, a lower build number are refused, since an older
   Android may not read the data. Build numbers count only when both are plain numbers, as Google's are. The disk is
   replaced before `config.json` says so, so an interrupted update is run again. `config.json` keeps the snapshot's ID
   until Android has started once: a build can drop a part the machine's boot configuration names, and then its screen
   restarts forever while `adbd` answers. Once a start has taken ten minutes, the window and `osmates vm info` say that
   it hasn't finished, and name that snapshot. OSMates doesn't revert by itself, since the update may not be the cause.
5. **A snapshot records the image** its `disk-2.img` holds. A revert and a clone of the snapshot take the record with
   the disk.
6. **No account.** A user name, a password, SSH keys, shared folders, a locale and user-data are refused for Android,
   and New Machine leaves them out.

## Consequences

- Copy-on-write clones make a machine cost what it writes. After an update, the snapshot from before keeps the old
  image's blocks.
- "Disk 2" and "Disk 3" show beside the person's disk wherever data disks are listed.

## Alternatives

- `system.img` and `instance.img`. Snapshots, clones, exports, moves and roaming would each need to know them.
- Settings written by `osmatesd` at creation. A clone would keep the source's serial number, and `osmatesd` would link
  the engine that signs them.
