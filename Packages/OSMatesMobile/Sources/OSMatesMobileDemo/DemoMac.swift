import CryptoKit
import Foundation
import OSMatesFakeMac
import OSMatesMobileApplication
import OSMatesMobileClient
import OSMatesMobileDevice
import OSMatesMobileDomain
import OSMatesMobileKeys
import OSMatesMobileQuestions
import OSMatesMobileTerminal
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import OpenAPIRuntime

// A Mac inside the app, for people without one and for App Review. The app talks to it with the same client.
public struct DemoMac: Sendable {
    public let mac: FakeMac
    public let paired: PairedMac
    private let agent: UserAgent
    private let confirmation: ConfirmationMiddleware
    public let signer: any AnswerSigning
    public let shells: any ShellOpening

    // `confirm` asks the person as a real Mac's key would, with the words for this request.
    public init(
        name: String, agent: UserAgent, pace: Duration = .milliseconds(400),
        confirm: @escaping @Sendable (String) async throws -> Void
    ) throws {
        self.agent = agent
        let key = P256.Signing.PrivateKey()
        let answering = P256.Signing.PrivateKey()
        var contents = FakeContents.demo(name: name)
        contents.pace = pace
        let mac = try FakeMac(
            caller: Caller(
                id: Self.caller, kind: .device, confirmationKey: key.publicKey, answerKey: answering.publicKey),
            contents: contents)
        self.mac = mac
        // Known as an iPhone, which an Apple Watch comes with.
        mac.api.desk.pair(
            Self.caller, name: "iPhone", kind: .init(.iPhone),
            keys: .init(answer: .init(answering.publicKey), confirmation: .init(key.publicKey)))
        confirmation = ConfirmationMiddleware(macID: mac.id, keyID: key.publicKey.thumbprint) { message in
            try await confirm(Confirming.reason)
            return try key.signature(for: message).rawRepresentation
        }
        signer = AnswerSigner(
            confirmation: SigningKey(publicKey: key.publicKey) { message in
                try await confirm(Confirming.reason)
                return try key.signature(for: message).rawRepresentation
            },
            answer: SigningKey(publicKey: answering.publicKey) {
                try answering.signature(for: $0).rawRepresentation
            })
        guard
            let paired = PairedMac(
                mac.api.desk.identity, deviceID: Self.caller, pin: KeyPin(sha256: Data()), addresses: [Self.address])
        else { throw MacFailure.unreachable }
        self.paired = paired
        shells = SSHShells(keys: try MemoryKeys())
        // The others have SSH off.
        for machine in contents.machines where machine.summary.system?.known == .linux {
            mac.api.terminals.set(DemoShell.host(name: machine.summary.name), for: machine.summary.id)
        }
    }

    private static let caller = "demo"
    static let address = MacAddress(host: "demo.local", kind: .localName)
}

extension DemoMac: MacConnecting {
    public func connect(to mac: PairedMac) async throws(MacFailure) -> MacConnection {
        guard let url = URL(string: "https://\(Self.address.text)") else { throw .unreachable }
        let link = RemoteMacLink(
            client: Client(
                serverURL: url, transport: self.mac.transport, agent: agent, confirmation: confirmation), mac: paired
        ) {
            [api = self.mac.api] path, _ in
            if let screen = api.screens.open(path, by: Self.caller) { return screen.channel }
            guard let terminal = api.terminals.open(path, by: Self.caller) else { throw MacFailure.unreachable }
            return terminal.channel
        }
        return MacConnection(link: link, address: Self.address, details: try await link.details())
    }
}

// The demo's list goes with the demo.
public actor DemoStore: MacStore {
    private var macs: [PairedMac]

    public init(_ macs: [PairedMac]) {
        self.macs = macs
    }

    public func load() -> [PairedMac] { macs }
    public func save(_ macs: [PairedMac]) { self.macs = macs }
}

// What the demo's person answered goes with the demo too.
public actor DemoQuestionStore: QuestionStore {
    private var kept: KeptQuestions

    public init(_ kept: KeptQuestions = KeptQuestions()) { self.kept = kept }

    public func load() -> KeptQuestions { kept }
    public func save(_ kept: KeptQuestions) { self.kept = kept }
}

// The demo's Mac is in the app, so nothing of it comes from outside.
public struct NoCloud: QuestionCloud {
    public init() {}

    public func state() async -> CloudState { .notInThisBuild }
    public func subscribe() async throws { throw CloudFailure.notInThisBuild }
    public func unsubscribe() async throws { throw CloudFailure.notInThisBuild }
    public func questions(of macs: [PairedMac]) async throws -> [AgentQuestion] { [] }
    public func send(_ answer: SentAnswer) async throws { throw CloudFailure.notInThisBuild }
}

public struct NoNotices: QuestionNotices {
    public init() {}

    public func permission() async -> NotificationPermission { .notAsked }
    public func ask() async -> Bool { false }
    public func clear(_ questions: [AgentQuestion], of macID: String) async {}
    public func clearNews() async {}
    public func say(_ failure: LostAnswer, about question: AgentQuestion?, macName: String) async {}
}

// The demo is in the app, so no network change is one for it.
public struct NoPaths: NetworkPaths {
    public init() {}

    public func changes() -> AsyncStream<NetworkPath> { AsyncStream { $0.finish() } }
}

extension DemoMac {
    // A question as one of the demo's agents asks it.
    public enum Example: Sendable {
        case machine, sharingMachine, newMachines, folder, file, forward, destination, usb, deleteMachine
        // Of a kind only a later app knows.
        case laterKind

        public var id: String { question.id }

        fileprivate var question: Components.Schemas.Question {
            switch self {
            case .machine: FakeContents.machine
            case .sharingMachine: FakeContents.sharingMachine
            case .newMachines: FakeContents.newMachines
            case .folder: FakeContents.folder
            case .file: FakeContents.file
            case .forward: FakeContents.forward
            case .destination: FakeContents.destination
            case .usb: FakeContents.usb
            case .deleteMachine: FakeContents.deleteMachine
            case .laterKind: FakeContents.laterKind
            }
        }
    }

    // Gives its ID.
    @discardableResult
    public func ask(_ example: Example, lasting: Duration = .seconds(600)) -> String {
        let question = example.question
        mac.api.questions.ask(question, lasting: TimeInterval(lasting.components.seconds))
        return question.id
    }

    // As when it was answered on the Mac or another device. `duration` is what an Allow is for.
    public func end(
        _ id: String, as reason: QuestionClosing.Reason, by closer: QuestionClosing.Closer,
        lasting duration: AllowDuration? = nil
    ) {
        let how: Components.Schemas.Closing.ReasonPayload.Known =
            switch reason {
            case .allowed: .allowed
            case .denied: .denied
            case .expired: .expired
            case .withdrawn, .other: .withdrawn
            case .replaced: .replaced
            }
        let device: String? =
            switch closer {
            case .thisDevice: Self.caller
            case .otherDevice: "another-device"
            case .mac: nil
            }
        let decision = duration.map { Components.Schemas.Decision(isAllowed: true, duration: .init(text: $0.rawValue)) }
        mac.api.questions.close(id, as: how, by: device, decision: decision)
    }

    public func askNothing() { for question in FakeContents.demoQuestions { mac.api.questions.forget(question.id) } }

    // Nobody turned recording on, or no agent came since.
    public func forgetRecordings(isRecording: Bool) {
        mac.api.changeMac {
            $0.recordings = [:]
            $0.recorded = isRecording ? ["ubuntu"] : []
        }
    }

    // Files a person deleted at the Mac.
    public func loseRecordedMedia() {
        mac.api.changeMac { contents in
            for index in contents.recordings["ubuntu", default: []].indices {
                contents.recordings["ubuntu"]?[index].media = [:]
            }
        }
    }

    // A Mac on which nobody made a machine yet.
    public func empty() { mac.api.removeAllMachines() }

    public func wasAsked(for path: String) -> Bool {
        mac.transport.requests.contains { $0.path?.contains(path) == true }
    }

    // The next machine stops on its way, or the next suspend.
    public func failNextCreation() {
        mac.api.failNext(.create, with: ProblemError(502, .imageUnavailable, "The download stopped."))
    }

    public func refuseNotifications() {
        mac.api.refuseNotifications(
            ProblemError(409, .notificationsUnavailable, "This Mac isn’t signed in to iCloud."))
    }

    public func failNextSuspend() {
        mac.api.failNext(.suspend, with: ProblemError(409, .cannotSuspend, "The Mac’s disk is full."))
    }
}
