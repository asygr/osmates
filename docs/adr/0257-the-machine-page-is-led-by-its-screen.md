---
status: accepted
date: 2026-12-17
---

# ADR-0257: The machine page is led by its screen, with the next step beside its name

- Amends [ADR-0155](0155-library-window-and-shared-engine.md) points 2, 8 and 9 and
  [ADR-0047](0047-library-window-and-machine-creator.md).

## Context

- The machine page was a grouped `Form`: the last screen, then Status, Agent, Connect, Usage, Storage and Discs, each a
  grey box of rows. Start and Show Window were small toolbar buttons far from the machine's name and picture.
- Usage, storage and the disc drive took as much room as what the person came for, while the inspector beside them held
  other facts of the same kind.
- The toolbar drew the machine's name and state, and the form drew the state again.

## Decision

1. **The screen leads.** The page starts with the machine's last screen, its corners concentric with the window, as wide
   as it can be while it takes at most three fifths of the height. The text below has the picture's width. A machine
   without a picture starts at its name. The app reads no new picture for this.
2. **Name, state, next step.** Below the picture: the name as a bold title, the system and the state in words, and the
   next step as the one prominent button beside them: Start, Resume, Open, or Open in Terminal for a headless machine.
   Shut Down, Force Stop… or Cancel Start is beside it. What a failure says to do stands there too. The engine orders
   them in a placement of its own, `overviewHeading`, which leaves out what can't be done now.
3. **Notices, not sections.** What needs the person is a line with its symbol and its button: a failure, a pause of the
   host's, a volume that is away, a disk in many pieces, a network that is off, a memory budget that is passed. A
   machine that simply runs or is off has none.
4. **Agent and Connect** are the two sections, as plain content under a heading. The agent's Take Control or Resume
   Agent shows; End Agent Session, Undo Agent Session… and Show Agent Activity are in its More menu.
5. **The inspector has the rest**: Usage while it runs, Storage, Disc with Insert… and Eject and the drop of an ISO,
   the guest's host name and agent, then the facts it had.
6. **The toolbar** keeps New Machine, the view picker, Machine Settings, the inspector's button and the search. On the
   page the title is not drawn, since the page has it; the window keeps it for the Window menu and VoiceOver.
   An inactive window draws a line under the toolbar at all times; the page hides it until something scrolls there.
7. **A creation** has the same page: the live screen while a system installs, its step and progress, and Stop
   Creating…, Resume or Delete. What it was asked for is in the inspector.
8. **The empty library** and every other page with nothing to show but what it says are one view, `MessagePage`, which
   the machine window's page ([ADR-0256](0256-toolbar-and-content-are-one-surface.md) point 5) uses too: a symbol, a
   bold title, one line, and extra large buttons with one prominent.

## Consequences

- With the inspector hidden, the page shows no usage, storage or disc. Nothing the person needs to stay in control is
  there: a passed memory budget and a disk in many pieces are notices on the page.
- On the Snapshots view there is no Start or Shut Down in the toolbar. They are in the Machine menu, the context menu
  and one click away on Overview.
- A headless machine has no picture, so its page starts at its name.

## Alternatives

- The picture as a full-width backdrop under the toolbar: it covers the toolbar's title with the guest's own screen, and
  a light guest under a dark app reads badly.
- The buttons on the picture: they hide part of it, and the picture is the guest's.
- Keeping the lifecycle button in the toolbar as well: the same button twice in one view.
