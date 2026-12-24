---
status: accepted
date: 2026-12-24
---

# ADR-0282: One yes for each machine, and after it only what crosses into the Mac or can't be undone asks

- Builds on [ADR-0077](0077-agent-permissions-approvals-and-leases.md) for who an agent is, the lease and the session's
  snapshot, and on [ADR-0275](0275-failures-carry-their-cause.md) for words in the person's language.

## Context

[ADR-0077](0077-agent-permissions-approvals-and-leases.md) gave an agent nine scopes on each machine, later ten. In use:

- One task met several questions about the same machine, each with a list of scopes that few people could tell apart.
- Allowing a program as an administrator gives everything inside the guest. Scopes for input, files or snapshots
  beside it protected nothing.
- A copy asked for each file. Two sessions of one program asked the same thing twice. An answer for one copy was spent
  although the call then failed because the person had paused the machine.
- Access to a machine the agent had made ended with its grant for new machines, so work of the day before asked again.
- The question's link had to be opened from the client. Several clients don't take URL elicitation, open only https
  links, or decline without asking anyone.

The machine is the sandbox. What an agent does inside it is undone with a snapshot; what leaves it is not.

## Decision

1. **What asks.** A question is one of these, and nothing else asks:

   | Question | A yes covers | Lasts |
   |---|---|---|
   | Make virtual machines | making and cloning machines, throwaway ones, and using what it made | always or the session |
   | Use a machine it did not make | the screen, input, programs, files inside, snapshots, start and stop | always or the session |
   | Copy from, or into, a folder of the Mac | that direction and what the folder holds, on every machine it uses | always or this time |
   | Copy from, or into, a wide or hidden folder | that direction and what the folder holds | this time |
   | Copy, or write, one item of a wide folder | that direction and that path | this time |
   | Forward ports of the Mac | those ports | this time |
   | Reach a blocked destination | that rule | this time |
   | Attach a USB device | that device | this time |
   | Delete a machine it did not make | the deletion | this time |

   The machine question names the folders of the Mac the machine shares, which are part of the yes; a folder shared
   later asks again. "Always" is only for code signed by a developer or Apple; 24 hours take its place for ad hoc and
   unsigned code, and an unidentified program gets its session. The longest choice is preselected.

   A copy asks for the folder its item is in, or the nearest one that exists, with links and firmlinks resolved. A
   folder is wide when it is the home folder or holds it, is `~/Library`, or is `/Volumes`: an item there is asked about
   alone, so that a copy of `~/notes.txt` doesn't open `~/.ssh` and `~/.zshrc`. A folder is hidden when a part of its
   path below the home folder starts with a dot, or when it is in `~/Library`, where a file in `LaunchAgents` runs at
   the next login. `~/Library/Mobile Documents` and `~/Library/CloudStorage` hold iCloud Drive's and other clouds'
   documents, so only a part that starts with a dot is hidden there.
2. **What an agent made.** A machine an agent made is that agent's in every later session, while it may make machines
   and the machine shares no folder of the Mac. A clone is judged as its own.
3. **Whose answer it is.** An answer belongs to the program and what it asked, not to a session. Sessions of one
   program share an open question and its answer. A yes for the session is that session's. A yes for this time is for
   the sessions that asked, and ends after 10 minutes unused.
4. **All questions first.** `osmatesd` finds everything a call needs before it runs, asks for one at a time, and uses up
   the answers for this time together, last, once the profile, the refusals and the lease let the call go ahead. Two
   calls can't use one answer, and an answer for this time counts only for the very thing it was given for, not for what
   a folder holds.
5. **Don't Allow** refuses exactly what the question asked, to that program, for 10 minutes. Refusing a folder leaves
   the machine usable.
6. **Taking back.** End Session, Undo Agent Session and a revocation of the machine take that one program's yes for that
   machine, one it had by making it too. The machine question comes at its next call. The person's allowing it ahead
   gives it back.
7. **View Only** is a grant on one machine that lets the program look and refuses the rest without a question. It
   goes before every other access and outlives End Session. There is no limit per client; `osmates mcp --profile`
   stays as the list of tools a session offers.
8. **The call waits.** `osmates mcp`, `osmates-remoted` and `osmates agent` wait inside the call and send
   `notifications/progress` at once and every 5 seconds when the client gave a progress token; the command prints one
   line on stderr. There is no link, no elicitation and no state for a retry. The wait stays below what each client lets a
   call run: 10 minutes in Claude Code, Visual Studio Code and OpenCode, 9 in Gemini CLI, 240 seconds in Codex, 200 in
   Claude Desktop, 45 in any other. After it, the result says that nothing ran and that the same call goes on
   waiting. The client's name only sets this time.
9. **When a question ends.** It closes 10 minutes after it came, 30 seconds after the last call that waited for it
   ended or was cancelled, or when what it asks changed. Its end gives nothing. `osmatesd` alone settles an answer, an end
   and a cancellation, in one order, so an operation runs at most once.
10. **In OSMates.** When a question comes and no app follows questions, `osmatesd` opens the app hidden. Only the app,
    its notification, a paired device and a signed-in browser answer. An answer with one tap, without Face ID, a
    passcode or a passkey, exists for one thing: using a machine that shares no folder of the Mac, for the session,
    from an unlocked iPhone, iPad or Watch. Such a machine holds nothing of the Mac's, and a snapshot takes back what an
    agent did in it. Everything else, a longer answer too, is confirmed. A browser always confirms an Allow, since a
    page can't say that the person is there. `osmatesd` decides which it is and refuses an unconfirmed Allow of
    anything else.
11. **Ahead of a run nobody watches.** `osmates agents allow` gives everything a question can: `--new-machines`, `--vm`,
    `--copy-from`, `--copy-into`, and with `--vm` `--forward`, `--destination`, `--usb`, `--delete` and `--view-only`.
    `agents revoke` takes the same options. A grant answers the open question it covers. The person may allow a wide or
    hidden folder this way or in Permissions, and it covers what the folder holds. A program with the person's own shell
    can run `osmates agents allow` as it can run any `osmates` command, and is the person
    ([ADR-0143](0143-agent-commands-share-mcp-sessions.md)). What an agent gets while a question is open doesn't name
    the command.
12. **Programs in a machine** ([ADR-0131](0131-guest-initiated-snapshots-reverts-and-restarts.md)) are allowed with a
    machine grant, which gives them snapshots, reverts and restarts of their own machine as before.
13. **Old grants.** `Permissions.json` of another form reads as no grants. Nothing is converted.

These points of ADR-0077 stay as they are: the callers `osmatesd` serves, identity from the code signature, the lease,
the session's snapshot, what is never an agent's, and the audit trail.

## Consequences

- Most tasks meet one question, or two when they copy a file.
- A yes gives the whole machine. A person who wants less gives View Only or a clone without shared folders.
- A yes for a folder counts on every machine the program uses. The question says so.
- A client that ends calls early gets a result to call again with, and the question stays open 30 seconds for it.
- People who allowed agents before are asked again once.
- The official app's `applinks:osmates.com` domain and osmates.com's approval page serve only earlier releases.

## Alternatives

- Fewer scopes in the same question: any split below "use this machine" is one the agent can get around inside it.
- Asking the client to show the question: whatever runs in the client can answer it, and support differs in each.
- MCP tasks for the wait: too few clients take them.
- A yes for each file everywhere: a job of many copies asks as many times, and people stop reading. It stays for a wide
  folder's items, where a yes for the folder would give too much.
