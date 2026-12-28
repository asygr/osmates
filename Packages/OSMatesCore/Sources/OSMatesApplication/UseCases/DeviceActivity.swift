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
        guard let event = words else { return nil }
        self.init(
            id: record.seq, time: date, sessionID: by.kind == .agent ? by.session : nil, actor: actor,
            actorName: by.client ?? (actor == .osmates ? "OSMates" : "This Mac"), event: event,
            outcome: Outcome(outcome?.result))
    }

    private static func words(_ operation: String, _ detail: [String: AuditValue]) -> Event? {
        if operation == "personControl", case .string(let change)? = detail["change"] {
            return PersonControl(rawValue: change).map(words)
        }
        return operations[operation] ?? JobKind(rawValue: operation).flatMap(words)
    }

    private static func words(_ change: PersonControl) -> Event {
        switch change {
        case .pause: .tookControl
        case .resume: .returnedControl
        case .end: .endedSession
        }
    }

    // The app and the command line order most work as jobs, which the trail has by their kind.
    private static func words(_ job: JobKind) -> Event? {
        switch job {
        case .createMachine: .created
        case .resumeCreation: .continuedCreation
        case .cloneMachine: .madeAsCopy
        case .deleteMachine: .deleted
        case .startMachine: .started
        case .startFromDisk: .startedFromDisk
        case .suspend: .suspended
        case .shutDown: .shutDown
        case .restart: .restarted
        case .forceStop: .forcedToStop
        case .snapshot: .tookSnapshot
        case .revert: .reverted
        case .deleteSnapshot: .deletedSnapshot
        case .undoSession: .undidSession
        case .signIn: .signedIn
        case .execute: .ranProgram
        case .run: .ranProgramInCopy
        case .transfer: .copiedFiles
        case .installApp: .copiedFromMac
        case .clipboard: .copiedThroughClipboard
        case .workspacePush: .copiedWorkspace
        case .workspaceDiff: .tookWorkspaceChanges
        case .exportDisk: .exportedDisk
        case .pushTemplate: .sentToRegistry
        case .compactDisk: .compactedDisk
        case .growDisk: .grewDisk
        case .updateMacOS: .updatedMacOS
        case .updateFirmware: .updatedFirmware
        case .moveMachine: .movedToVolume
        case .roam: .movedThroughStore
        case .sendMachine: .movedToMac
        // A paired device hands over no file.
        case .updateAndroid: nil
        // About no machine that is there.
        case .moveImageCache, .pullTemplate: nil
        }
    }

    static let tools: [String: Event] = [
        "screen_capture": .lookedAtScreen,
        "screen_text": .searchedScreen,
        "screen_elements": .readControls,
        "element_action": .usedControl,
        "input_actions": .usedInput,
        "type_text": .typedText,
        "vm_exec": .ranProgram,
        "vm_run": .ranProgramInCopy,
        "vm_read_file": .readFile,
        "vm_write_file": .wroteFile,
        "vm_push": .copiedFromMac,
        "vm_install_app": .copiedFromMac,
        "vm_pull": .copiedToMac,
        "vm_workspace_push": .copiedWorkspace,
        "vm_workspace_diff": .tookWorkspaceChanges,
        "vm_read_clipboard": .readClipboard,
        "vm_write_clipboard": .wroteClipboard,
        "vm_snapshot": .tookSnapshot,
        "vm_revert": .reverted,
        "vm_start": .started,
        "vm_stop": .shutDown,
        "vm_suspend": .suspended,
        "vm_rename": .renamed,
        "vm_grow_disk": .grewDisk,
        "vm_resize": .resizedDisplay,
        "vm_apps_only": .showedAppsOnly,
        "vm_usb_attach": .attachedUSB,
        "vm_usb_detach": .detachedUSB,
        "vm_clone": .cloned,
        "vm_forward": .changedForwards,
        "vm_egress": .changedNetworkAccess,
        "control_acquire": .startedSession,
        "control_release": .releasedSession,
        "vm_sign_in": .signedIn,
    ]

    private static let operations: [String: Event] = [
        "start": .started, "startMachine": .started,
        "startMachineFromDisk": .startedFromDisk,
        "stop": .stopped, "shutDownMachine": .shutDown,
        "forceStopMachine": .forcedToStop, "restartMachine": .restarted,
        "suspendMachine": .suspended, "pause": .paused,
        "resume": .resumed, "resumeMachine": .resumed,
        "cloneMachine": .cloned, "deleteMachine": .deleted,
        "createSnapshot": .tookSnapshot, "takeSnapshot": .tookSnapshot,
        "revertSnapshot": .reverted,
        "deleteSnapshot": .deletedSnapshot,
        "editSnapshot": .changedSnapshot,
        "updateSnapshot": .renamedSnapshot,
        "keepSnapshot": .keptSnapshot,
        "releaseSnapshot": .releasedSnapshot,
        "changeSetting": .changedSettings,
        "updateSettings": .changedSettings,
        "growDisk": .grewDisk,
        "changeNetwork": .changedNetwork,
        "changeForwards": .changedForwards,
        "isolate": .isolated,
        "acquireControl": .startedSession,
        "releaseControl": .releasedSession,
        "endAgentSession": .endedSession,
        "takeControl": .tookControl, "returnControl": .returnedControl,
        "undoAgentSession": .undidSession,
        "answerApproval": .answeredQuestion,
        "perform": .usedInput,
        "openView": .openedScreen,
        "moveMachine": .movedToMac, "takeMachineBack": .takenBack,
        "attachUSB": .attachedUSB,
        "detachUSB": .detachedUSB,
        "signIn": .signedIn,
        "openTerminal": .openedTerminal,
        "acceptHostKeys": .acceptedHostKeys,
        "uploadFile": .sentFile, "downloadFile": .receivedFile,
        "getClipboard": .readClipboard,
        "setClipboard": .wroteClipboard,
    ]
}

extension ServedStep.Outcome {
    init(_ result: AuditOutcome.Result?) {
        self =
            switch result {
            case .ok, nil: .done
            case .refused: .refused
            case .asked: .asked
            case .failed, .cancelled: .failed
            }
    }
}
