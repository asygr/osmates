import Foundation
import OSMatesDomain

// What happened to one machine, from the trail, newest first.
struct DeviceActivity: Sendable {
    let audit: any AuditService
    // The trail is every machine's, so a read of one stops after this many of its pages and says where it goes on.
    var pages = 20

    func page(
        of machine: FoundMachine, session: String? = nil, actor: ServedStep.Actor? = nil, before: UInt64? = nil,
        limit: Int
    ) async throws -> (steps: [ServedStep], next: UInt64?) {
        var steps: [ServedStep] = []
        // A result comes before its call here.
        var outcomes: [UInt64: AuditOutcome] = [:]
        var cursor: AuditCursor?
        var last: UInt64?
        if before == 0 { return ([], nil) }
        // Results of this page's calls can be among what the page before it showed.
        if let before {
            let newer = try await audit.auditRecords(AuditQuery(seqs: before...UInt64.max, limit: 500))
            for record in newer.entries.compactMap(Self.record) where record.type == .result {
                if let ref = record.ref { outcomes[ref] = record.outcome }
            }
        }
        for _ in 0..<pages {
            let page = try await audit.auditRecords(
                AuditQuery(
                    seqs: before.map { 0...($0 - 1) }, newestFirst: true, before: cursor, limit: 500))
            for record in page.entries.compactMap(Self.record) {
                last = record.seq
                if record.type == .result, let ref = record.ref { outcomes[ref] = record.outcome }
                guard record.type == .call, Self.isAbout(machine, record),
                    let step = ServedStep(record, outcome: record.outcome ?? outcomes[record.seq]),
                    session == nil || step.sessionID == session, actor == nil || step.actor == actor
                else { continue }
                steps.append(step)
                if steps.count == limit { return (steps, record.seq) }
            }
            guard let next = page.next else { return (steps, nil) }
            cursor = next
        }
        return (steps, last)
    }

    private static func record(_ entry: AuditEntry) -> AuditRecord? {
        try? JSONDecoder().decode(AuditRecord.self, from: Data(entry.text.utf8))
    }

    private static func isAbout(_ machine: FoundMachine, _ record: AuditRecord) -> Bool {
        guard let about = record.machine else { return false }
        if let id = about.id { return id == machine.id }
        // A request names a machine by any of its names or its ID.
        return about.name.map {
            MachineReference($0).names(
                id: machine.id, name: machine.name, hostName: machine.listed.configuration?.hostName)
        } ?? false
    }
}

extension ServedStep {
    // Nil for what only reads, as each look at a list is.
    init?(_ record: AuditRecord, outcome: AuditOutcome?) {
        guard let by = record.by, let date = record.date else { return nil }
        let words = record.tool.flatMap { Self.tools[$0.name] } ?? record.op.flatMap { Self.words($0, record.detail) }
        let actor: Actor =
            switch by.kind {
            case .agent: .agent
            case .app, .cli, .window, .remote, .device: .person
            case .osmatesd, .guest: .osmates
            }
        guard let (action, title) = words else { return nil }
        self.init(
            id: record.seq, time: date, sessionID: by.kind == .agent ? by.session : nil, actor: actor,
            actorName: by.client ?? (actor == .osmates ? "OSMates" : "This Mac"), action: action, title: title,
            outcome: Outcome(outcome?.result))
    }

    private static func words(_ operation: String, _ detail: [String: AuditValue]) -> (Action, String)? {
        if operation == "personControl", case .string(let change)? = detail["change"] {
            return PersonControl(rawValue: change).map(words)
        }
        return operations[operation] ?? JobKind(rawValue: operation).flatMap(words)
    }

    private static func words(_ change: PersonControl) -> (Action, String) {
        switch change {
        case .pause: (.takeControl, "Took control")
        case .resume: (.returnControl, "Gave control back")
        case .end: (.endSession, "Ended the agent’s session")
        }
    }

    // The app and the command line order most work as jobs, which the trail has by their kind.
    private static func words(_ job: JobKind) -> (Action, String)? {
        switch job {
        case .createMachine: (.create, "Created it")
        case .resumeCreation: (.create, "Went on creating it")
        case .cloneMachine: (.clone, "Made it as a copy")
        case .deleteMachine: (.delete, "Deleted it")
        case .startMachine: (.power, "Started it")
        case .startFromDisk: (.power, "Started it from its disk")
        case .suspend: (.power, "Suspended it")
        case .shutDown: (.power, "Shut it down")
        case .restart: (.power, "Restarted it")
        case .forceStop: (.power, "Forced it to stop")
        case .snapshot: (.takeSnapshot, "Took a snapshot")
        case .revert: (.revert, "Reverted to a snapshot")
        case .deleteSnapshot: (.changeSettings, "Deleted a snapshot")
        case .undoSession: (.revert, "Undid the agent’s session")
        case .signIn: (.signIn, "Signed in")
        case .execute: (.run, "Ran a program")
        case .run: (.run, "Ran a program in a copy")
        case .transfer: (.copyFile, "Copied files")
        case .clipboard: (.useClipboard, "Copied files through the clipboard")
        case .workspacePush: (.copyFile, "Copied a workspace in")
        case .workspaceDiff: (.copyFile, "Took the workspace’s changes")
        case .exportDisk: (.copyFile, "Exported a disk")
        case .pushTemplate: (.copyFile, "Sent it to a registry")
        case .compactDisk: (.changeSettings, "Compacted the disk")
        case .growDisk: (.changeSettings, "Made the disk larger")
        case .updateMacOS: (.changeSettings, "Updated macOS")
        case .updateFirmware: (.changeSettings, "Updated its firmware")
        case .moveMachine: (.move, "Moved it to another volume")
        case .roam: (.move, "Moved it through its store")
        case .sendMachine: (.move, "Moved it to another Mac")
        // About no machine that is there.
        case .moveImageCache, .pullTemplate: nil
        }
    }

    private static let tools: [String: (Action, String)] = [
        "screen_capture": (.look, "Looked at the screen"),
        "screen_text": (.look, "Looked for text on the screen"),
        "screen_elements": (.look, "Read the screen’s controls"),
        "element_action": (.useControl, "Used a control"),
        "input_actions": (.click, "Used the keyboard and pointer"),
        "type_text": (.type, "Typed text"),
        "vm_exec": (.run, "Ran a program"),
        "vm_run": (.run, "Ran a program in a copy"),
        "vm_read_file": (.readFile, "Read a file"),
        "vm_write_file": (.writeFile, "Wrote a file"),
        "vm_push": (.copyFile, "Copied files from the Mac"),
        "vm_pull": (.copyFile, "Copied files to the Mac"),
        "vm_workspace_push": (.copyFile, "Copied a workspace in"),
        "vm_workspace_diff": (.copyFile, "Took the workspace’s changes"),
        "vm_read_clipboard": (.useClipboard, "Read the clipboard"),
        "vm_write_clipboard": (.useClipboard, "Wrote the clipboard"),
        "vm_snapshot": (.takeSnapshot, "Took a snapshot"),
        "vm_revert": (.revert, "Reverted to a snapshot"),
        "vm_start": (.power, "Started it"),
        "vm_stop": (.power, "Shut it down"),
        "vm_suspend": (.power, "Suspended it"),
        "vm_rename": (.changeSettings, "Renamed it"),
        "vm_grow_disk": (.changeSettings, "Made the disk larger"),
        "vm_resize": (.changeSettings, "Changed the display’s size"),
        "vm_apps_only": (.changeSettings, "Showed the apps without the desktop"),
        "vm_usb_attach": (.changeSettings, "Attached a USB device"),
        "vm_usb_detach": (.changeSettings, "Detached a USB device"),
        "vm_clone": (.clone, "Cloned it"),
        "vm_forward": (.changeNetwork, "Changed port forwards"),
        "vm_egress": (.changeNetwork, "Changed network access"),
        "control_acquire": (.startSession, "Took the machine"),
        "control_release": (.endSession, "Gave the machine back"),
        "vm_sign_in": (.signIn, "Signed in"),
    ]

    private static let operations: [String: (Action, String)] = [
        "start": (.power, "Started it"), "startMachine": (.power, "Started it"),
        "startMachineFromDisk": (.power, "Started it from its disk"),
        "stop": (.power, "Stopped it"), "shutDownMachine": (.power, "Shut it down"),
        "forceStopMachine": (.power, "Forced it to stop"), "restartMachine": (.power, "Restarted it"),
        "suspendMachine": (.power, "Suspended it"), "pause": (.power, "Paused it"),
        "resume": (.power, "Resumed it"), "resumeMachine": (.power, "Resumed it"),
        "cloneMachine": (.clone, "Cloned it"), "deleteMachine": (.delete, "Deleted it"),
        "createSnapshot": (.takeSnapshot, "Took a snapshot"), "takeSnapshot": (.takeSnapshot, "Took a snapshot"),
        "revertSnapshot": (.revert, "Reverted to a snapshot"),
        "deleteSnapshot": (.changeSettings, "Deleted a snapshot"),
        "editSnapshot": (.changeSettings, "Changed a snapshot"),
        "updateSnapshot": (.changeSettings, "Renamed a snapshot"),
        "keepSnapshot": (.changeSettings, "Kept a snapshot"),
        "releaseSnapshot": (.changeSettings, "Let a snapshot go"),
        "changeSetting": (.changeSettings, "Changed a setting"),
        "updateSettings": (.changeSettings, "Changed settings"),
        "growDisk": (.changeSettings, "Made the disk larger"),
        "changeNetwork": (.changeNetwork, "Changed the network"),
        "changeForwards": (.changeNetwork, "Changed port forwards"),
        "isolate": (.changeNetwork, "Isolated it"),
        "acquireControl": (.startSession, "Took the machine"),
        "releaseControl": (.endSession, "Gave the machine back"),
        "endAgentSession": (.endSession, "Ended the agent’s session"),
        "takeControl": (.takeControl, "Took control"), "returnControl": (.returnControl, "Gave control back"),
        "undoAgentSession": (.revert, "Undid the agent’s session"),
        "answerApproval": (.answer, "Answered a question"),
        "perform": (.click, "Used the keyboard and pointer"),
        "openView": (.look, "Opened the screen"),
        "moveMachine": (.move, "Moved it to another Mac"), "takeMachineBack": (.move, "Took it back"),
        "attachUSB": (.changeSettings, "Attached a USB device"),
        "detachUSB": (.changeSettings, "Detached a USB device"),
        "signIn": (.signIn, "Signed in"),
        "openTerminal": (.run, "Opened a terminal"),
        "acceptHostKeys": (.changeSettings, "Accepted its new SSH keys"),
        "uploadFile": (.writeFile, "Sent it a file"), "downloadFile": (.readFile, "Got a file from it"),
        "getClipboard": (.useClipboard, "Read the clipboard"),
        "setClipboard": (.useClipboard, "Wrote the clipboard"),
    ]
}

extension ServedStep.Outcome {
    fileprivate init(_ result: AuditOutcome.Result?) {
        self =
            switch result {
            case .ok, nil: .done
            case .refused: .refused
            case .asked: .asked
            case .failed, .cancelled: .failed
            }
    }
}
