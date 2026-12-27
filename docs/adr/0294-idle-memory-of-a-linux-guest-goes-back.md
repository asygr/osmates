---
status: accepted
date: 2026-12-27
---

# ADR-0294: Memory a Linux guest no longer uses goes back to the Mac while it runs

## Context

- A page a guest touched stayed in the worker's footprint until the machine stopped, whatever the guest did with it
  since ([ADR-0097](0097-guest-memory-counted-once.md)).
- `madvise` gives nothing of `hv_vm_allocate`'s memory back on macOS 27: measured before this decision.
- Linux tells a virtio balloon which of its memory is free, by free page reporting (VIRTIO 1.3, 5.5,
  `VIRTIO_BALLOON_F_REPORTING`). It keeps the pages of a report aside until the device returns their buffers. It
  reports whole page blocks, 2 MiB or more with 4 KiB pages, 2 s after they became free. Files it caches aren't free.
- The driver sets up inflateq and deflateq whatever the device offers. The specification gives reporting_vq the number
  4; Linux, from 6.1 to today's main branch, gives it the first number no other queue took, 2 on a device that offers
  reporting alone.
- virtio-win's balloon driver doesn't report free pages, and neither does FreeBSD's.
- Probes on macOS 27.0.1, a Mac mini M4 Pro, with ad hoc signed programs on Hypervisor.framework:

  | Question | Result |
  |---|---|
  | A vCPU uses a block while the guest doesn't have it | It exits with the address in the block. Run again after the map, with its PC as it was, the instruction gives the right result: loads and stores, pairs, writeback, SIMD, exclusives, atomics, `DC ZVA`, `DC CIVAC`, a fetch, a table walk, and accesses across either end. 18 of 18 with a 16 KiB and a 4 KiB granule, 8 of 8 at EL2 |
  | Host threads use the block meanwhile, 20 s | 148,993 replacements beside 6.0 million accesses of host threads, 506,882 file reads into the block and 1,230 writes from it: no wrong value, no fault, the memory beside it unchanged |
  | A Metal buffer made over the block without a copy | It keeps the old pages until it goes. The engine makes none over RAM |
  | Cost of a 2 MiB block | 0.012 ms, the same after 200,000 on 4 GiB |
  | What stays | 9 MB of footprint on 4 GiB and 28 MB on 16 GiB after every block was replaced many times, which no longer grew |

## Decision

1. **A block is replaced, not emptied.** `GuestRAM.giveBack(blockAt:)` allocates 2 MiB with `hv_vm_allocate`, unmaps the
   block from the guest, moves the new memory over the block's host address with `mach_vm_remap`, maps it for the
   guest and lets go of the new memory's first address. Guest and host addresses stay, so `GuestMemory` stays one
   pointer. The allocation comes first and a failed remap maps the old block again, so a refusal changes nothing. A
   block the guest can't get back ends the machine with the reason.
2. **Host threads need no lock.** The remap takes the old memory's place in one step, so a disk, network or GPU thread
   finds the old memory or the new, never none. I/O under way keeps the old pages.
3. **A vCPU waits and runs again.** A data or instruction abort in RAM takes the lock a replacement holds, and the
   vCPU enters the guest again with its PC unchanged. Translation, access flag and permission faults count: macOS
   passes on the fault it was handling when the block went away. After 100 aborts in a row without a replacement
   between them the machine stops with the exception, as for any fault the engine can't handle. In the GPU's memory
   an access flag fault now runs again as a translation fault does
   ([ADR-0193](0193-accelerated-gpu-on-the-engine.md)).
4. **A virtio balloon that only listens.** PCI `1af4:1045`, class `ff0000`, with free page reporting as its one feature
   and five queues of 128. Every queue after deflateq reports, so 2 and 4 both work. `num_pages` is 0 for good, and what
   a driver puts in inflateq comes back with nothing done: OSMates takes no memory from a guest
   ([ADR-0170](0170-host-memory-heat-and-displays.md) point 2).
5. **Whole blocks only.** The device replaces the aligned 2 MiB blocks inside a reported range and answers the rest. A
   guest that reported single pages could otherwise split its memory into a VM region for each. `mincore` skips the
   blocks the Mac never gave.
6. **No work after a reset.** The reports run on the device's own queue. Each block is replaced under the device's lock
   and only while the device wasn't reset since the report, as the guest may use the pages again after one. A save and
   a stop wait for the block under way; a save returns the rest of the report with its memory unchanged.
7. **Linux on the engine only.** A machine gets the device at its next cold start, as it got the entropy device
   ([ADR-0227](0227-engine-starts-without-waiting.md)): no key in `config.json`, no setting. It takes the slot after the
   entropy device. With 24 disks the bus is full, and the machine starts without it.
8. **Saves are smaller by themselves.** A returned page is one the guest never touched, which `memory.bin` leaves out and
   a restore reads as zeros ([ADR-0064](0064-hypervisor-memory-and-suspend.md) point 6).

## Consequences

- Debian 13 (Linux 6.12, 4 KiB pages) at 4 CPUs and 4 GiB on the engine, in a program of its own without osmatesd,
  while a guest process filled 2 GiB and freed them. The footprint of the process that runs the machine:

  | Round | Full | 8 to 10 s after the guest freed it |
  |---|---|---|
  | 1 | 2.58 GiB | 1.07 GiB |
  | 2 | 2.97 GiB | 1.15 GiB |
  | 3, after a suspend and a resume | 2.35 GiB | 1.10 GiB |
  | 4, with the guest's `virtio_balloon` unloaded | 3.01 GiB | 3.01 GiB |

  The suspend in round 2 wrote 0.44 GiB. In another run of 12 rounds every peak from the 6th on was 2.89 GiB, and the
  last ended at 1.03 GiB. The guest found no wrong byte in what it filled or in the 64 MiB it kept.
- What is free in pieces under 2 MiB stays with the guest.
- The app's memory number is the worker's footprint ([ADR-0149](0149-worker-memory-budget-and-notifications.md)), so it
  falls when the guest frees memory. No words change.
- Memory comes back only once Linux frees it. A guest full of cached files keeps them.
- A guest that lies about its free pages loses their contents, as a guest that scribbles over its own memory does.
- A guest with `init_on_free` or page poisoning turns reporting off itself, as the device doesn't offer
  `VIRTIO_BALLOON_F_PAGE_POISON`.
- `osmates-state-probe give-back` replaces blocks for 5 s while two vCPUs, two host threads and file reads use them. The
  integration tests run it: six runs replaced 114,203 blocks and 2,512 aborts waited, with no wrong value.
  `givesBackWhatLinuxFrees` runs a Linux guest through osmatesd. The fuzz target `virtio-balloon` covers
  the queues.
- Not measured: a nested guest that touches a block on its way, a desktop with 3D, a guest with 16 or 64 KiB pages, and
  macOS 26.4 to 26.6.

## Alternatives

- **Inflating the balloon.** It takes memory the guest may need, which ADR-0170 turned down.
- **Leaving the block unmapped until the guest touches it.** A host thread that used it would crash the worker.
- **A new allocation for the guest alone.** The host's address would keep the old pages.
- **Blocks down to a host page.** Nothing would bound the VM regions a guest makes.
- **The work on the vCPU that rang.** That CPU of the guest would stand still for up to 32 blocks.
- **A device for Windows and FreeBSD.** Their drivers have nothing to say to it.
- **Only translation faults waiting.** The stress run stopped three times out of three with an access flag fault in a
  block being replaced (syndrome `0x9200004b`).
