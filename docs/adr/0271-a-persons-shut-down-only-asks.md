---
status: accepted
date: 2026-12-23
---

# ADR-0271: A Shut Down a person chooses only asks the guest, wherever it is chosen

## Context

- Shut Down did two things. In a machine's window it pressed the power button, let the guest decline and never cut
  power ([ADR-0048](0048-the-machine-window.md) point 15). In the library, the menu bar, Machine Settings, Snapshots,
  Shortcuts, a Quit, the update sheet and on a paired device it was `vm stop`'s shutdown
  ([ADR-0049](0049-shut-down-through-the-guest-agent.md)): through the agent, which closes Windows and macOS apps
  without asking to save, and a power cut after 30 seconds.
- A person could lose unsaved work by choosing the same words in another place.
- A caller without a person needs the time limit: a script, an agent, a runner pool, and a logout, which macOS gives up
  after 45 seconds ([ADR-0091](0091-quitting-a-machine-asks-first.md)).
- A guest gives no answer to a press. macOS shows its own dialog after `requestStop`, a Windows with its display off can
  take the press as a wake ([ADR-0060](0060-stops-wait-for-windows-servicing.md) point 6), and some Linux systems ignore
  the button.
- Windows ignores the button at its lock screen. On 24 December 2026 a Windows 11 26H2 (build 26300) with a locked user
  stayed on after each of 4 presses, the last one 13 seconds after the press before it had turned the display on. The
  agent's `power/off` then shut it down at once, but closes apps without asking. The Windows had shown "This app is
  preventing shutdown" after an earlier press, given the shutdown up a minute later and locked, so a second try meets
  the lock screen.

## Decision

1. **One path.** `VirtualMachineRunner.requestShutDown()` is the window's Shut Down and the only one that asks.
   osmatesd reaches it through `VirtualMachineService.requestShutDown(_:)` and `MachineControl.requestShutDown()`. It
   returns once the guest was asked, and nothing it starts turns a machine off.
2. **Who asks.** The library, the menu bar, Machine Settings, Shut Down and Compact, Shortcuts and App Intents, a
   person's Quit, the update sheet, and a paired Mac, iPhone or browser. A device goes on sending `stop`, which osmatesd
   serves by asking.
3. **Who keeps the time limit.** `osmates vm stop`, `vm_stop`, agents, runner pools, the watchdog, an owner's end, an
   update finished without the app and macOS's quit. An agent's session is refused `requestShutDown`.
4. **What the machine says.** `VirtualMachineStatus.shutDownRequest` is `asked` for the notice's 2 minutes, longer while
   Windows shows update work, then `unanswered` for 2 minutes. A Windows on the engine that is still on is asked for
   its session every 20 seconds, and one whose user's screen is locked is `unanswered` from then on, with
   `shutDownObstacle` `screenLocked`. An agent that doesn't answer in time ends nothing early. The state stays
   `running`, or `paused` while the machine is held: a guest the person paused through those 2 minutes did not shut
   down either. A guest the host holds for its volume or its TPM after it was asked counts as `unanswered` while the
   hold lasts, also when the room lent to it ends, and as `asked` again if the hold ends within the 2 minutes.
5. **A guest that did not shut down** runs on, and the place that asked says so, and to unlock Windows first when
   its screen was locked:
   - the library's row and page say "Did Not Shut Down", the page with Show Window and Force Stop;
   - Machine Settings shows the same two buttons where the hardware waits;
   - Shut Down and Compact brings the machine's window forward and compacts nothing;
   - a shortcut's result says that the machine is still on;
   - the update sheet marks its step failed, with the reason.
6. **Quit.** ADR-0091 points 10 and 12: the worker waits, and the person keeps waiting, forces the stop or cancels.
7. **Machines that cannot be asked.** One the host holds for a full volume or an unsaved TPM state is refused, with
   Force Stop left. One a person paused, or paused for room, is resumed first, as from the window
   ([ADR-0073](0073-guest-disk-space-and-kernel-faults.md) point 3). A suspended machine keeps its memory. One that
   waits for its start leaves the line, one that is stopping already is joined. A Quit ends an installation, and a
   machine not made yet never starts. A Quit whose Shut Down the host's hold refuses asks to force the stop instead.
8. **Windows installing updates** is waited for, with its percent, and never counts as a guest that declined.
9. **A throwaway clone with a workspace** gives its diff first
   ([ADR-0082](0082-workspaces-and-shares-on-virtualization.md) point 11), then its guest is asked. It keeps the
   workspace until it is off, so the stop after a declined Shut Down takes the diff again. A stop with a time limit
   that comes during the diff joins it and keeps its limit.
10. **A worker of another build** says in its announcement that it can ask, and what became of the request
    ([ADR-0093](0093-daemon-updates-restore-running-machines.md) point 14). A worker of a build before 0.9.0 says
    neither and knows only the timed end, so a person's Shut Down of its machine is refused as in use by another
    build; its window's Shut Down and `vm stop` still work.

## Consequences

- No Shut Down loses unsaved work by itself. Force Stop is the one control that cuts power.
- A Shut Down can leave a machine on: a headless Linux that ignores the button stays on until Force Stop or `vm stop`,
  which asks its agent.
- Quitting several machines with Shut Down chosen can leave some workers open, each with its question.
- A paired iPhone or browser has no Force Stop, so a guest that hangs is turned off at the Mac.
- An update started from the sheet waits for the person when a guest declines.
- Restart still stops with the time limit.

## Alternatives

- A longer time limit for a person's Shut Down: it still cuts power while the guest asks about unsaved work.
- The agent's `power/off` without its force flags: Windows then shuts down the agent's own session interactively, which
  is not guaranteed (ADR-0049), and the press already asks the signed-in session.
- The agent's `power/off` for a locked Windows: it closes the user's apps without asking to save.
- A press again at Keep Waiting: Windows and macOS may take a second press for something else while they show a dialog.
- A flag on `stop`: every caller would have to remember it, and the default would stay the one that cuts power.

## Amendments

- Amends point 15 of [ADR-0048](0048-the-machine-window.md), the first consequence of
  [ADR-0049](0049-shut-down-through-the-guest-agent.md), points 5 and 6 of
  [ADR-0060](0060-stops-wait-for-windows-servicing.md), point 3 of
  [ADR-0073](0073-guest-disk-space-and-kernel-faults.md), points 5, 8, 9, 10, 12 and 16 of
  [ADR-0091](0091-quitting-a-machine-asks-first.md), point 6 of
  [ADR-0047](0047-library-window-and-machine-creator.md), point 11 of
  [ADR-0082](0082-workspaces-and-shares-on-virtualization.md), points 6, 7 and 14 of
  [ADR-0093](0093-daemon-updates-restore-running-machines.md), points 4 and 5 of
  [ADR-0109](0109-machine-sleep-and-wake-behavior.md), point 6 of
  [ADR-0180](0180-app-intents-for-library-machines.md) and the consequence of
  [ADR-0237](0237-macos-machines-start-in-recovery.md) on macOS Recovery's power button.
