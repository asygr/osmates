import Foundation
import OSMatesRemoteAPI
import OSMatesRemoteProtocol

// What a FakeMac has. The default is little, for tests of the contract.
public struct FakeContents: Sendable {
    public typealias Schemas = Components.Schemas

    public struct Picture: Sendable {
        public var png: Data
        // Another one is another ETag.
        public var version: Int

        public init(png: Data, version: Int = 1) {
            self.png = png
            self.version = version
        }
    }

    public struct Recorded: Sendable {
        public var recording: Schemas.Recording
        // Oldest first.
        public var steps: [Schemas.RecordingStep]
        // The pictures and the video, by media ID.
        public var media: [String: Data]

        public init(_ recording: Schemas.Recording, steps: [Schemas.RecordingStep], media: [String: Data] = [:]) {
            self.recording = recording
            self.steps = steps
            self.media = media
        }
    }

    public var name = "Mac Studio"
    public var model: String?
    public var macOSVersion = "27.1"
    public var appVersion = "0.9.0"
    public var addresses = [Schemas.Address(host: "mac-studio.local", port: 7331, kind: .init(.localName))]
    public var machines = [machine("m1", "Debian"), machine("m2", "Windows 11"), machine("m3", "Ubuntu CI")]
    // By machine.
    public var pictures = ["m1": Picture(png: Data([0x89, 0x50, 0x4E, 0x47]))]
    // By snapshot. Without one it is the machine's.
    public var snapshotPictures: [String: Picture] = [:]
    public var usage: [String: Schemas.Usage] = [:]
    // What a machine's screen shows. One without a look sends no frames.
    public var screens: [String: ScreenLook] = [:]
    public var snapshots = [
        "m1": [
            snapshot("s3", "After the update", at: 2), snapshot("s2", "Clean", at: 1),
            snapshot("s1", "Before the update", at: 0, isKept: true),
        ]
    ]
    public var settings: [String: Schemas.Settings] = [:]
    // By machine, folder and path in it. A folder is there itself, before what is in it.
    public var files: [String: [String: [String: FakeFile]]] = [:]
    // Why nothing inside a machine can be reached, as without its guest agent.
    public var guestProblems: [String: ProblemError] = [:]
    // Newest first.
    public var activity: [String: [Schemas.ActivityStep]] = [:]
    // By machine, newest first.
    public var recordings: [String: [Recorded]] = [:]
    // Whether new sessions are recorded, by machine.
    public var recorded: Set<String> = []
    public var undo = [
        "m1": Schemas.SessionUndo(
            snapshotId: "s1", agent: "Claude Code", returnsTo: Date(timeIntervalSince1970: 0),
            savesFirst: .init(.disk), turnsOff: true)
    ]
    public var catalog: [Schemas.CatalogSystem] = []
    // Newest first, both.
    public var creations: [Schemas.Creation] = []
    public var jobs: [Schemas.Job] = []
    public var capabilities: [Schemas.Capability.Value1Payload] = []
    // How long a tenth of a job's step takes. Nil: a job is done at once, and a machine keeps the actions it was given.
    public var pace: Duration?
    // Asked when the Mac starts, whatever their times say.
    public var questions = [question]
    // Why no device gets notifications of questions.
    public var notificationsProblem: ProblemError?
    var snapshotCount = 0

    public init() {}

    private static let question = Schemas.Question(
        id: "q1", kind: .init(.useMachine), title: "Allow “Claude Code” to use “Debian”?",
        summary: [.init(text: "Use “Debian”")], agent: .init(name: "Claude Code", identity: .init(.signed)),
        machineId: "m1", machineName: "Debian",
        durations: [.init(duration: .init(.session), title: "For This Session")],
        risk: .init(.confirm), askedAt: Date(timeIntervalSince1970: 0), expiresAt: Date(timeIntervalSince1970: 0),
        useMachine: .init(needed: [.init(scope: .init(.observe), title: "See the screen")], offered: []))

    private static func machine(_ id: String, _ name: String, _ state: Schemas.MachineState.Value1Payload = .running)
        -> Schemas.Machine
    {
        let running = ProblemError(409, .machineRunning, "“\(name)” is running. Shut it down first.").problem
        let isOff = state == .off
        return .init(
            summary: .init(
                id: id, name: name, state: .init(state), isTemplate: false,
                actions: [
                    .init(kind: .init(.start), isAvailable: isOff, risk: .init(.ordinary)),
                    .init(
                        kind: .init(.delete), isAvailable: isOff, risk: .init(.confirm), problem: isOff ? nil : running),
                ]),
            displays: [.init(id: 1, width: 1920, height: 1200, isPrimary: true)],
            keyCombinations: [.init(title: "Ctrl+Alt+Delete", usages: [0xE0, 0xE2, 0x4C])],
            guest: .init(agentState: .init(.running)), hardware: .init(sharedFolders: [], usbDevices: []))
    }

    private static func snapshot(
        _ id: String, _ title: String, at time: TimeInterval, isKept: Bool = false
    ) -> Schemas.Snapshot {
        .init(
            id: id, name: title, title: title, createdAt: Date(timeIntervalSince1970: time), contents: .init(.disk),
            origin: .init(.person), isKept: isKept, hasPicture: false)
    }
}
