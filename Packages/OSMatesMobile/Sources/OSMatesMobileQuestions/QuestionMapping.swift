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
        self.init(
            id: question.id, macID: opened.macID, title: question.title, summary: question.summary.text,
            asker: Asker(question.agent), machineID: question.machineId, machineName: question.machineName,
            subject: subject, durations: (question.durations ?? []).map(QuestionOffer.init),
            canBeAllowedHere: question.canBeAllowedHere && question.risk.known != nil && subject.isKnown,
            quickAllow: question.quickAllow.map(QuestionAnswer.init), askedAt: question.askedAt,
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
            decision: closing.decision.map(QuestionAnswer.init))
    }
}

extension AgentQuestion.Subject {
    init(_ question: Schemas.Question) {
        let read: Self? =
            switch question.kind.known {
            case .useMachine: question.useMachine.map { .useMachine(.init($0)) }
            case .createMachines: question.createMachines.map { .createMachines(.init($0)) }
            case .useAgain: question.useAgain.map { .useAgain($0.restores.map(AgentQuestion.Restored.init)) }
            case .copyFile: question.copyFile.map { .copyFile(.init($0)) }
            case .readFile: question.readFile.map { .readFile(path: $0.path, purpose: $0.purpose.text) }
            case .deleteMachine: question.deleteMachine.map { .deleteMachine(snapshotCount: $0.snapshotCount) }
            case .forwardPorts: question.forwardPorts.map { .forwardPorts($0.forwards.map(AgentQuestion.Forward.init)) }
            case .reachAddress: question.reachAddress.map { .reachAddress(.init($0)) }
            case nil: nil
            }
        self = read ?? .other
    }
}

extension AgentQuestion.Access {
    init(_ access: Schemas.Access) {
        self.init(
            needed: access.needed.map(QuestionOffer.init), offered: access.offered.map(QuestionOffer.init),
            administrator: access.administrator, folders: (access.shares ?? []).map(SharedFolder.init))
    }
}

extension AgentQuestion.Restored {
    init(_ grant: Schemas.RestoredGrant) {
        self.init(
            machineName: grant.machineName, scopes: grant.scopes.map(QuestionOffer.init),
            folders: (grant.shares ?? []).map(SharedFolder.init), duration: grant.duration?.title)
    }
}

extension AgentQuestion.Copy {
    init(_ copy: Schemas.Question.CopyFilePayload) {
        self.init(
            isToMac: copy.direction.known.map { $0 == .toMac }, macPath: copy.macPath, guestPath: copy.guestPath,
            folder: copy.folder)
    }
}

extension AgentQuestion.Forward {
    init(_ forward: Schemas.PortForward) {
        self.init(
            transport: forward.transport, macPort: forward.macPort, guestAddress: forward.guestAddress,
            guestPort: forward.guestPort)
    }
}

extension AgentQuestion.Destination {
    init(_ destination: Schemas.Question.ReachAddressPayload) {
        self.init(
            address: destination.destination, transport: destination.transport, ports: destination.ports,
            reason: destination.reason?.text)
    }
}

extension SharedFolder {
    init(_ share: Schemas.Share) { self.init(path: share.folder, isReadOnly: share.isReadOnly) }
}

extension QuestionOffer {
    init(_ offer: Schemas.ScopeOffer) { self.init(offer.scope.text, offer.title) }
    init(_ offer: Schemas.DurationOffer) { self.init(offer.duration.text, offer.title) }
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
    init(_ decision: Schemas.Decision) {
        self.init(
            isAllowed: decision.isAllowed, scopes: Set((decision.scopes ?? []).map(\.text)),
            duration: decision.duration?.text)
    }
}

extension Schemas.GivenDecision {
    init(_ answer: QuestionAnswer) {
        self.init(
            isAllowed: answer.isAllowed,
            scopes: answer.scopes.isEmpty ? nil : answer.scopes.sorted().map { .init(text: $0) },
            duration: answer.duration.map { .init(text: $0) })
    }
}

extension Schemas.Words {
    var text: String { map(\.text).joined() }
}
