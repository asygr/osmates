---
status: accepted
date: 2026-12-17
---

# ADR-0256: A toolbar and the content below it are one surface, and a machine's last screen lies behind its page

- Amends [ADR-0048](0048-the-machine-window.md) points 13, 16 and 18 and
  [ADR-0231](0231-current-macos-design-language.md) point 2.

## Context

- A stopped machine's window showed a small symbol, a title and a button on an empty background, under a toolbar with a
  background of its own. Nothing on it said which machine it was, and the two parts looked like two windows.
- A standard window draws a title bar background as soon as its content is not at the top of a scroll view, and a sticky
  list header draws one more band under it.
- osmatesd keeps each machine's last screen ([ADR-0047](0047-library-window-and-machine-creator.md) point 7). A paused
  Virtualization.framework machine's screen is read from its window, which the page covers, so the library's picture of
  such a machine was the page.

## Decision

1. **One surface.** In every window of the app and the worker, a toolbar shows no background or separator of its own
   over the content at rest. A window whose content is a page of its own runs that page up under the toolbar:
   `fullSizeContentView`, `titlebarAppearsTransparent` and no separator, with the page's controls in the safe area. A
   list's section headers are plain rows, which do not stick.
2. **A running display stays below the toolbar.** The toolbar never covers the guest. The window takes the page's form
   only while the page shows, and gives the display its place back with the size it had, so a pause asks the guest for
   no size. A window the person sized meanwhile asks once, after the resume.
3. **The last screen is the page's background.** The page of a machine that is paused, stopped, suspended or failed has
   the machine's last screen behind it, filled to the window's edges under `.regularMaterial`. This is the one material
   in the content layer: a window background, never a card. Without a picture the page has the window's background and
   the state's symbol.
4. **Where the picture comes from.** A stopped machine's is osmatesd's. A paused machine's is read once as the pause
   begins, before the page covers the display, and the runner serves it as the machine's thumbnail until the guest runs
   again. The page waits for a picture for at most 1 second.
5. **The page.** A bold title that names the machine or what holds it, one line on what happens next, and extra large
   buttons with one prominent: Start or Resume, which Return presses. A failure offers Show in Library, where its
   recovery actions are. A full disk offers Open Storage Settings. A machine that can't shut down while it is held offers
   Force Stop.

## Consequences

- A screenshot of a paused Virtualization.framework machine that an agent takes still shows the page.
- The last screen of a stopped machine shows on the Mac's screen, blurred, as the library shows it sharp. Deleting the
  machine or its window takes it away.
- With Reduce Transparency on, the material is opaque and the picture doesn't show.

## Alternatives

- The last screen sharp, with the buttons on a glass panel over it: it reads as a running machine.
- No picture: the window says nothing of which machine it is.
- `fullSizeContentView` on the running display too: the toolbar would cover the guest's first lines, or the display
  would have to size itself to the safe area on every path of [ADR-0044](0044-display-follows-the-window.md).
- A picture from osmatesd for a paused machine too: it can be 30 seconds old, and on Virtualization.framework it is the
  page.
