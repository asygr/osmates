---
status: accepted
date: 2026-12-27
---

# ADR-0293: A Windows machine prints to the Mac's printers, and the person answers each document's print panel

## Context

- A Windows guest reaches a printer on the network only where its network lets it, and one on the Mac's USB port not at
  all while the Mac has it.
- Windows 11 on Arm has a driver for IPP printers in the box, the Microsoft IPP Class Driver, and
  `Add-Printer -IppURL` adds a printer on it by its address. It sends PDF to a printer that takes
  `application/pdf`. Microsoft is ending third-party printer drivers in Windows Update.
- In a Windows 11 Pro 26H2 guest the driver spoke plain HTTP to an address of the guest's own loopback, one connection
  a request, and showed each job's state as the printer said it. Windows took the printer's `printer-uuid` for its
  device's container, and made the printer the default of the signed-in person by itself.
- The guest agent already carries TCP connections to the host as tunnels
  ([ADR-0084](0084-port-forwards-through-the-guest-agent.md)).
- The guest is untrusted. Its PDF is input to a large parser, and the worker has no App Sandbox.

## Decision

1. **The way in.** The Windows agent's `printer/next` {`tunnel`, `waitMs`} listens on 127.79.83.53:631 in the guest,
   waits at most 10 seconds for a connection, and answers `accepted` once that connection is the tunnel of that id. The
   same id asked for again answers for the connection that has it, so a lost answer loses none. The listener closes
   once the host has not asked for 30 seconds. From there on it is a tunnel of ADR-0084, 8 at once beside the
   forwards' own. Nothing listens on the Mac. The Linux and macOS agents answer with -32007.
2. **The printer.** `OSMatesPrinting`, which only the worker links, answers IPP 1.1 and 2.0 over HTTP/1.1 (RFC 8010, RFC
   8011): Print-Job, Validate-Job, Create-Job, Send-Document, Cancel-Job, Get-Job-Attributes, Get-Jobs,
   Get-Printer-Attributes, Cancel-My-Jobs and Close-Job. It takes PDF alone, uncompressed, and does not claim
   `ipp-everywhere`, as PWG 5100.14 asks such a printer for PWG raster. HTTP is read by the credential proxy's strict
   reader ([ADR-0160](0160-proxy-credentials.md)), which moves to `OSMatesHTTP`. One request a connection, `POST` only, and
   only for the printer's own address in `Host`, so a page in the guest's browser can't rebind a name to it.
3. **Bounds.** A request's attributes are 64 KiB, 2,000 items and 4 collections deep; its head comes in 10 seconds, its
   attributes in 30, each piece of a document in 60. A document is 512 MiB at most, 20 jobs and 1 GiB wait, and 2 GiB
   stay free on the Mac's disk; past that the guest is told `server-error-busy` or `client-error-request-entity-too-large`.
   A document goes to a file of mode 0600 in the worker's temporary folder, and goes when its job ends.
4. **The person prints.** Each document opens the Mac's print panel, one at a time: a sheet on the machine's window, or
   a panel of its own while only the machine's apps show. A group of the panel names the machine and the document. It
   offers the printer and the copies, with what Windows chose for copies, sides, paper and grey set.
5. **Nobody there.** Without a window the document waits, and a notification says so. It goes away when the document
   ends, the machine stops or is deleted.
6. **The state in Windows.** A waiting job is `pending-held`, one the Mac's print system took or the person saved is
   `completed`, one cancelled at the panel `canceled` with `job-canceled-at-device`, and one that could not be printed
   `aborted`. A job cancelled in Windows takes its panel away.
7. **Who opens the PDF.** OSMates does not. It checks that the file starts with `%PDF-` and gives it to the printer the
   person chose with Core Printing's `PMPrinterPrintWithFile`, so the Mac's print system reads it as it reads any
   program's job. Save as PDF, Open in Preview and the PDF menu's services get a copy that is quarantined
   ([ADR-0129](0129-quarantining-files-transferred-from-guests.md)). So the panel has no preview, page range or scale.
8. **The setting.** `macPrinter` in `config.json`, for Windows with a display: Machine Settings > Sharing, and
   `vm set --mac-printer`. Absent is off and leaves Windows alone. It applies to a running machine. It is a line in the
   machine's reach ([ADR-0243](0243-machine-reach-and-isolation.md)), and `vm isolate` turns it off. MCP has no
   tool that sets it, and an agent's sandbox refuses it.
9. **The printer in Windows.** At each hand-out of the agent and each change of the setting, the worker looks for the
   printer by its UUID, so under any name, and adds or removes it with `Add-Printer` and `Remove-Printer` as
   LocalSystem. The UUID is one constant, so a clone's printer is found too. It adds it once someone is signed in, and
   then gives that person their former default printer back with `Win32_Printer.SetDefaultPrinter`. After three failed
   tries, 30 seconds apart, the machine's activity says why.
10. **Copies.** A person's clone and a start without saving changes keep the setting. An agent's clone has it off, and off
    removes the printer its disk came with.
11. **Suspend, snapshots, `osmatesd`.** Jobs live in the worker: a suspend, a revert or a stop ends them, and Windows
    finds a job the next worker doesn't know. Job numbers never repeat across workers. A restart of `osmatesd` changes
    nothing.

## Consequences

- A guest never prints by itself. A program in it can put up one panel after another while the setting is on, until the
  person turns it off.
- `completed` means the Mac's print system has the document, not that paper came out.
- The Mac's print system, a printer or Preview still parses the guest's PDF, after the person chose so.
- Any program and any account in the guest can print, as with a printer on its network.
- Windows shows a held job and goes on with the next one.
- Until someone signs in, a machine whose setting was just turned on has no printer.
- A person without a default printer, and one who signs in to a second account later, get whichever Windows picks, which
  may be this one.

## Alternatives

- **PDFKit's print operation in the worker.** It has a preview, and parses the guest's PDF in a process with the
  person's whole account.
- **PDFKit in a sandboxed helper.** It would give the preview safely, for a new signed bundle and a window from
  another process.
- **A port on the Mac.** Any program on the Mac, or on its network, could print as the machine.
- **IPP Everywhere in full.** PWG raster and JPEG are two more formats of the guest's to read, and Windows needs neither.
- **A printer driver or port monitor of our own.** It needs Microsoft's signature.
- **Print without asking, or Always Allow.** The guest could then print by itself.
- **Jobs kept over a suspend.** Windows keeps its own copy and can print it again.
- **Linux guests.** CUPS speaks IPP, but its queue is added in another way, and whether `everywhere` takes a printer
  without PWG raster is not known.
- **A key of the managed policy.** Left for when an organization asks for it.
