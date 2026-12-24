import CryptoKit
import Foundation
import OSMatesMobileDomain
import OSMatesRemoteAPI
import OSMatesRemoteProtocol

typealias Schemas = Components.Schemas

extension QuestionReader {
    public init(_ macs: [PairedMac]) {
        self.init(
            macs: macs.compactMap { mac in
                (try? P256.Signing.PublicKey(x963Representation: mac.signingKey)).map {
                    Mac(signingKey: $0, deviceID: mac.deviceID)
                }
            })
    }
}

extension AgentQuestion {
    // Of what the Mac signed, never of what stands beside it.
    public init(_ opened: OpenedQuestion, closing: Components.Schemas.Closing? = nil) {
        let question = opened.question
        let subject = Subject(question)
        let durations = question.durations.compactMap { AllowDuration(rawValue: $0.text) }
        self.init(
            id: question.id, macID: opened.macID, title: question.title, summary: question.summary,
            asker: Asker(question.agent), machineID: question.machineId, machineName: question.machineName,
            subject: subject, durations: durations,
            canBeAllowedHere: question.canBeAllowedHere && question.risk.known != nil && subject != .other
                && !durations.isEmpty,
            quickAllow: question.quickAllow.flatMap { AllowDuration(rawValue: $0.text) }, askedAt: question.askedAt,
            expiresAt: question.expiresAt, token: opened.token, closing: closing.map(QuestionClosing.init))
        if !canBeAllowedHere { quickAllow = nil }
    }
}

extension QuestionClosing {
    public init(_ closing: Components.Schemas.Closing) {
        let reason: Reason =
            switch closing.reason.known {
            case .allowed: .allowed
            case .denied: .denied
            case .expired: .expired
            case .withdrawn: .withdrawn
            case .replaced: .replaced
            case nil: .other
            }
        self.init(
            reason, at: closing.at,
            by: closing.by == nil ? .mac : closing.isByCaller == true ? .thisDevice : .otherDevice,
            decision: closing.decision.flatMap(QuestionAnswer.init))
    }
}

extension AgentQuestion.Subject {
    init(_ question: Schemas.Question) {
        let read: Self? =
            switch question.kind.known {
            case .newMachines: .newMachines
            case .machine: question.machine.map { .machine($0.shares.map(SharedFolder.init)) }
            case .folder: question.folder.flatMap(AgentQuestion.MacItem.init).map { .folder($0) }
            case .file: question.file.flatMap(AgentQuestion.MacItem.init).map { .file($0) }
            case .forward: question.forward.map { .forward($0.forwards.map(AgentQuestion.Forward.init)) }
            case .destination: question.destination.map { .destination(rule: $0.rule, reason: $0.reason) }
            case .usb:
                question.usb.map {
                    .usb(.init(name: $0.name, vendorID: $0.vendorId, productID: $0.productId, serial: $0.serial))
                }
            case .deleteMachine: question.deleteMachine.map { .deleteMachine(snapshotCount: $0.snapshotCount) }
            case nil: nil
            }
        let namesMachine = ![.newMachines, .folder, .file].contains(question.kind.known)
        self = namesMachine && question.machineName == nil ? .other : read ?? .other
    }
}

extension AgentQuestion.MacItem {
    // Nil for an access this version doesn't know.
    init?(_ item: Schemas.MacItem) {
        guard let access = item.access.known else { return nil }
        self.init(path: item.path, isInto: access == .into)
    }
}

extension AgentQuestion.Forward {
    init(_ forward: Schemas.PortForward) {
        self.init(
            transport: forward.transport, macPort: forward.macPort, guestAddress: forward.guestAddress,
            guestPort: forward.guestPort)
    }
}

extension SharedFolder {
    init(_ share: Schemas.Share) { self.init(path: share.folder, isReadOnly: share.isReadOnly) }
}

extension Asker {
    init(_ asker: Schemas.Asker) {
        let identity: Identity =
            switch asker.identity.known {
            case .signed: .signed(by: asker.signer)
            case .apple: .apple
            case .adHoc: .adHoc
            case .unsigned: .unsigned
            case .unidentified: .unidentified
            case .guest: .guest
            case .remote: .remote
            case nil: .unknown
            }
        self.init(name: asker.name, identity: identity, reportedName: asker.reportedName, device: asker.device)
    }
}

extension QuestionAnswer {
    // Nil for a duration this version doesn't know.
    init?(_ decision: Schemas.Decision) {
        guard decision.isAllowed else {
            self = .deny
            return
        }
        guard let duration = decision.duration.flatMap({ AllowDuration(rawValue: $0.text) }) else { return nil }
        self = .allow(duration)
    }
}

extension Schemas.GivenDecision {
    init(_ answer: QuestionAnswer) {
        switch answer {
        case .deny: self.init(isAllowed: false)
        case .allow(let duration): self.init(isAllowed: true, duration: .init(text: duration.rawValue))
        }
    }
}
