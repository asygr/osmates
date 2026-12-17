---
status: accepted
date: 2026-12-17
---

# ADR-0259: Dialogs are as tall as what they ask, and Agents are plain pages

- Amends [ADR-0155](0155-library-window-and-shared-engine.md) points 10 and 11,
  [ADR-0107](0107-agent-window-and-machine-access-settings.md) point 10 and [ADR-0200](0200-the-persons-own-agent-over-acp.md).

## Context

- Most dialogs were a grouped `Form` over a line and a row of buttons, in a window or sheet of one fixed size. Two
  choices left half of it empty, and nine permissions scrolled.
- The Agent Question window opened 760 points tall for a question of two lines. What the agent asked for was one grey
  box among seven.
- Credentials listed each credential and, indented under it, each machine that holds it, so a row said nothing without
  the one above.
- A recording was a table of steps beside a small screen, with its facts in a form above both.

## Decision

1. **One dialog.** A sheet or a question window is a `SheetPage`: a bold title, one line that says what it does, the
   fields in a columns form, and large glass buttons over the content, one of them prominent at most. It is as tall as
   its content, grows with it, and scrolls once the screen has no more room. A problem stays above the buttons. There
   are two widths, for a question and for a form.
2. **Return never gives anything away.** A button that gives an agent, a machine or a cloud client access, erases a
   security key or signs out takes no Return. Where the choice is allowing or not, neither button is prominent. Sign
   Out is prominent and still not the default.
3. **The Agent Question window** leads with the program's icon, what it wants to do, who signed it and what it calls
   itself. It asks for what the agent needs as switches. Everything else it could have is under Allow more, which says
   how many of those are on. The window is `.contentSize`.
4. **Permissions and Credentials** are plain lists on the window's own background, a bold heading for each group. A
   credential is one row, with the machines that hold it and for how long at the trailing side, or Grant… where none
   does. What is done to one machine's grant is in the row's menu, and Revoke asks which machine where there are
   several.
5. **A recording plays.** The step's screen, video, output, tree or details is as large as the page gives it. Under it
   are Previous, Next and a slider over the steps, then what the step did, who did it, where and when. The steps are a
   list at the trailing side. The machine, agent, session and span are behind Info in the toolbar. What is missing from
   the recording, and that it still records, are lines over the screen.
6. **Recordings** are a grid of their last screens, each with its machine, when it was made and how long it is. One
   click opens one. Sort is a menu, and Export… and Show in Finder are in a recording's own menu.
7. **Activity** leads with the action, then who asked, the machine, the outcome and the time. It stays a table, as one
   session is thousands of rows that a person sorts and scans by column.
8. **A paired Mac's machines** are rows with a symbol, the state and one button, and a window that has no picture from
   the other Mac says why with a machine's own message page.
9. **The person's own agent** has a conversation: their words at the trailing side on a tint, the agent's as plain text,
   and the field to ask in floating over it.
10. **Snapshots** are a list of their screens. A row has the picture, the name, when it was taken, what it holds besides
    the disk, what took it where the person didn't, a pin when it is kept and its size. The chosen row has Revert…, as
    the inspector does. Sort is a menu. Return renames, Space shows Quick Look, Delete asks, ⌘C copies the name, and
    the row's menu has every action, Keep included. A `List` of 200 snapshots sorts again in 30 to 68 ms on an M4 Pro,
    where the SwiftUI `Table` that `ListingTable` replaced took up to 745 ms.
11. **Connecting an app** says what it does in a sentence first. The exact change to the app's settings is behind a
    disclosure.
12. **Network Activity** lists traffic by where it went, newest first. A refused destination has Allow in its own row.
13. **Account** leads with the person: who is signed in and their edition, then this Mac's devices and tokens. Its
    sheets, the remote and report ones included, are dialogs of point 1.

## Consequences

- A dialog that grows moves its buttons. They stay at its lower edge, where they were.
- A credential held by several machines takes one click more to revoke on one of them.
- Snapshots have no columns to sort by a click or hide. The sort menu has every order the columns had.
- Finish Update names no versions, the sign-out sheet no longer says that running machines keep running, and Account
  no longer names this Mac: the Macs sheet does. Each was a line the person read past on the way to the button.

## Alternatives

- Keeping grouped forms and only resizing the windows: the boxes are what hid the question.
- Every permission in one list: it reads as if the agent asked for all of them.
- The steps of a recording under the screen: a long recording's list needs the height.
