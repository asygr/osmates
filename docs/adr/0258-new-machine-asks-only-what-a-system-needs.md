---
status: accepted
date: 2026-12-17
---

# ADR-0258: New Machine asks only what a system needs, beside the list of systems

- Amends [ADR-0047](0047-library-window-and-machine-creator.md) point 10,
  [ADR-0122](0122-file-opening-selects-machine-creator.md) and
  [ADR-0201](0201-setup-assistant-on-apples-on-device-model.md).

## Context

- New Machine had two steps. The first listed every template, so Ubuntu was there three times and Debian twice, each
  with its own download size. The second was a grouped form of up to eleven sections, most of them filled in well
  already.
- A person who wanted a Linux desktop scrolled past CPUs, the display, network access and shared folders to find the
  password, the only thing the form needed from them.
- Going back to look at another system lost the form.

## Decision

1. **One sheet.** The systems are a list at the leading side, and the chosen one's form is beside it. The sheet opens on
   the first system. There is no Continue and no Previous.
2. **Each system once.** A distribution is one row. Its form has an Edition of Desktop, Server or Server ISO, and
   opens on the desktop. A Linux disk image and an ISO are one row, with From in place of Edition. Another edition
   keeps what the person changed, such as the name, the account, network access and shared folders. The groups are
   Linux, Windows, macOS and Other, after the person's templates and the organization's images.
3. **The page asks** for the system's file where it takes one, the name, and the user name and password where the system
   signs in with one: a Linux desktop, Windows and macOS.
4. **Uses** says the CPUs, memory and disk in a line, then each change that decides what the machine can reach or where
   it is: network access, shared folders, the engine, the volume and user-data.
5. **Customize…** has the rest, as a grouped form in the same place: the host name, resources, display, 3D, language
   and region, keys, engine, Secure Boot, user-data, storage, and an import's identity and other disks. Done or Escape
   goes back. No setting is gone, and each starts as it did.
6. **A problem Customize… hides** shows under Uses, as does too little room on the disk, so Create is never off without
   a reason on the page.
7. **A file opened meanwhile**, or dropped on the list, takes the place of a form nobody changed. Over a changed form
   it waits, with Open Instead, or until the person chooses a system made from such a file.
8. **An import** shows what to do in the old machine first, and what stays behind, on its page. They are not settings.
9. **The welcome's Customize…** opens the same settings in a sheet of their own, without the list. The sheet has the
   user name and Start when ready too, which the welcome's page doesn't ask, and the page shows what keeps its Create
   Machine off.

## Consequences

- Choosing another system starts its form anew, as Previous did.
- A person who makes many servers takes one more step, the Edition, than with a row of its own.
- The setup assistant's Describe It is a row of the list, and its draft opens the system's page with what it changed.

## Alternatives

- Cards with each system's picture: they take the room of the form, and say no more than the name.
- Two steps with a shorter second one: going back still loses the form, and it needs a click that decides nothing.
- A disclosure in the page for the rest: an open one brings the long form back, and VoiceOver reads all of it.
