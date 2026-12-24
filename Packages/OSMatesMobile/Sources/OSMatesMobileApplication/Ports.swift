import Foundation
import OSMatesMobileDomain
import OSMatesScreenViewer

// Finds a Mac at its addresses and gives the first link its own key answers on.
public protocol MacConnecting: Sendable {
    func connect(to mac: PairedMac) async throws(MacFailure) -> MacConnection
}

public struct MacConnection: Sendable {
    public var link: any MacLink
    public var address: MacAddress
    public var details: MacDetails

    public init(link: any MacLink, address: MacAddress, details: MacDetails) {
        self.link = link
        self.address = address
        self.details = details
    }
}

// One connection to a Mac, with at most one event stream.
public protocol MacLink: Sendable {
    // Everything after the event with this ID, then what happens.
    func events(after id: String?) -> AsyncThrowingStream<MacEvent, any Error>
    func details() async throws(MacFailure) -> MacDetails
    func machines() async throws(MacFailure) -> [MachineSummary]
    func machine(_ id: String) async throws(MacFailure) -> MachineDetails
    func usage(of machineID: String) async throws(MacFailure) -> MachineUsage
    // Nil when the picture is still the one with `tag`.
    func picture(of machineID: String, unlessTagged tag: String?) async throws(MacFailure) -> MachinePicture?
    // One view of the machine's screen. It ends with this link.
    func openScreen(of machineID: String) async throws(MacFailure) -> any ScreenChannel
    // The agent stops until `returnControl`.
    func takeControl(of machineID: String) async throws(MacFailure)
    func returnControl(of machineID: String) async throws(MacFailure)
    // The text in the machine's clipboard.
    func clipboard(of machineID: String) async throws(MacFailure) -> String
    func setClipboard(of machineID: String, to text: String) async throws(MacFailure)
    // A page of a folder. The cursor is the page before's.
    func files(
        in place: MachinePlace, of machineID: String, after cursor: String?
    ) async throws(MacFailure) -> MachineFilePage
    // Writes `file` into the folder. The machine may give it another name.
    func upload(
        _ file: URL, named name: String, to place: MachinePlace, of machineID: String, key: OrderKey,
        progress: @escaping @Sendable (TransferProgress) -> Void
    ) async throws(TransferFailure) -> MachineFile
    // Writes a file of the machine to `file`, after what is there already when that is the version `tag` names.
    func download(
        _ place: MachinePlace, of machineID: String, to file: URL, continuing tag: String?,
        progress: @escaping @Sendable (TransferProgress) -> Void
    ) async throws(TransferFailure)
    // The way to the machine's SSH server for the holder of this key. It ends with this link.
    func openTerminal(of machineID: String, for publicKey: String) async throws(MacFailure) -> TerminalRoute
    // Takes these as the machine's host keys from here on.
    func acceptHostKeys(_ fingerprints: [String], of machineID: String, key: OrderKey) async throws(MacFailure)
    // Work under way, and what ended in the last hour, newest first.
    func jobs() async throws(MacFailure) -> [MacJob]
    func job(_ id: String) async throws(MacFailure) -> MacJob
    func creations() async throws(MacFailure) -> [Creation]
    func systems() async throws(MacFailure) -> [CatalogSystem]
    func estimate(of systemID: String, diskBytes: Int64?) async throws(MacFailure) -> SpaceEstimate
    func snapshots(of machineID: String) async throws(MacFailure) -> SnapshotList
    func picture(ofSnapshot id: String, of machineID: String) async throws(MacFailure) -> MachinePicture
    func rename(snapshot id: String, of machineID: String, to name: String) async throws(MacFailure) -> MachineSnapshot
    func keep(_ isKept: Bool, snapshot id: String, of machineID: String) async throws(MacFailure) -> MachineSnapshot
    func sessionUndo(of machineID: String) async throws(MacFailure) -> SessionUndo
    func activity(
        of machineID: String, by actor: ActivityStep.Actor?, after cursor: String?
    ) async throws(MacFailure) -> ActivityPage
    func settings(of machineID: String) async throws(MacFailure) -> MachineSettings
    func change(
        _ change: SettingsChange, of machineID: String, tag: String
    ) async throws(MacFailure) -> MachineSettings
    func change(
        _ change: NetworkChange, of machineID: String, tag: String, key: OrderKey
    ) async throws(MacFailure) -> MachineSettings
    // The same key is the same order, however often it arrives.
    func carryOut(_ order: MacOrder, key: OrderKey) async throws(MacFailure) -> OrderAnswer
    // Those whose signature is this Mac's, with the waiting ones first.
    func questions() async throws(MacFailure) -> [AgentQuestion]
    // The question as it is after the answer.
    func send(_ answer: SentAnswer) async throws(MacFailure) -> AgentQuestion
    // Whether the Mac pushes questions to this device through the iCloud account with this name.
    func setNotifications(_ isOn: Bool, account: String?) async throws(MacFailure) -> MacNotifications
    func recordings(of machineID: String, after cursor: String?) async throws(MacFailure) -> RecordingPage
    func steps(of recording: RecordingReference, after cursor: String?) async throws(MacFailure) -> RecordingStepPage
    func picture(_ id: String, of recording: RecordingReference) async throws(MacFailure) -> MachinePicture
    // As many of the video's bytes as there are. With `tag`, only of the file that had it.
    func video(
        _ id: String, of recording: RecordingReference, bytes: Range<Int64>, tag: String?
    ) async throws(MacFailure) -> MediaPart
    // The Apple Watches this iPhone added.
    func watches() async throws(MacFailure) -> [PairedWatch]
    func addWatch(_ watch: WatchIntroduction, key: OrderKey) async throws(MacFailure)
    func removeWatch(_ id: String) async throws(MacFailure)
    // The Mac forgets this device.
    func removeThisDevice() async throws(MacFailure)
    func close()
}

public struct OrderKey: Hashable, Sendable {
    public var id: UUID

    public init(_ id: UUID = UUID()) {
        self.id = id
    }
}

public struct MacEvent: Hashable, Sendable {
    public enum Change: Hashable, Sendable {
        // Everything missed was sent: read now.
        case caughtUp
        // Too much was missed: forget what was read.
        case resync
        // The Mac ends its streams.
        case stopping
        case mac
        case machine(String?)
        case job(String?)
        case creation
        case question
        // A heartbeat, or an event this version doesn't use.
        case nothing
    }

    // Where to go on after this event. Nil for a heartbeat.
    public var id: String?
    public var change: Change

    public init(id: String?, change: Change) {
        self.id = id
        self.change = change
    }
}

// Signs with this device's keys and seals for the Mac. A confirmed answer asks for Face ID, Touch ID or the passcode.
public protocol AnswerSigning: Sendable {
    func sign(
        _ answer: QuestionAnswer, to question: AgentQuestion, of mac: PairedMac, isConfirmed: Bool
    ) async throws(MacFailure) -> SentAnswer
    // Read again from what a notification carried, so nothing in between can change it.
    func question(token: String, of macs: [PairedMac]) -> AgentQuestion?
}

// The person's own iCloud, where a Mac and this device leave sealed records for each other.
public protocol QuestionCloud: Sendable {
    func state() async -> CloudState
    // This device gets a notification for every new question and closing.
    func subscribe() async throws
    func unsubscribe() async throws
    // What is there for this device: open questions and those a closing came for.
    func questions(of macs: [PairedMac]) async throws -> [AgentQuestion]
    func send(_ answer: SentAnswer) async throws
}

// Read in the background too, after the first unlock.
public protocol QuestionStore: Sendable {
    func load() async throws -> KeptQuestions
    func save(_ kept: KeptQuestions) async throws
}

// The system's notifications.
public protocol QuestionNotices: Sendable {
    func permission() async -> NotificationPermission
    // The system asks once. Later it answers what the person said then.
    func ask() async -> Bool
    // Takes away what the Mac's list says is over, and what was said about how its questions ended.
    func clear(_ questions: [AgentQuestion], of macID: String) async
    // Takes away every notification that says less than the app shows once iCloud was read.
    func clearNews() async
    // The person answered from a notification and it didn't count. Nil for a question that can't be opened.
    func say(_ failure: LostAnswer, about question: AgentQuestion?, macName: String) async
}

// Why an answer from a notification didn't count.
public enum LostAnswer: Hashable, Sendable {
    // No way to the Mac took it. It can be given again.
    case notSent
    // The Mac no longer has the question.
    case gone
    // The Mac said no.
    case refused
    // This device couldn't read the question or sign the answer.
    case failed
}

public protocol PairingService: Sendable {
    func code(in text: String) throws(PairingFailure) -> ScannedCode
    // Asks the Mac. Only for the first Mac are the device's keys made.
    func ask(
        _ target: PairingTarget, as device: DeviceDescription, isFirst: Bool
    ) async throws(PairingFailure) -> any PairingConversation
}

// One request on a Mac, from the six digits to the answer.
public protocol PairingConversation: Sendable {
    var digits: String { get }
    // Returns once the person at the Mac allowed this device.
    func allowed() async throws(PairingFailure) -> PairedMac
    func cancel() async
    func close()
}

public protocol MacStore: Sendable {
    func load() async throws -> [PairedMac]
    func save(_ macs: [PairedMac]) async throws
}

// What the widgets read, in the folder they share with the app.
public protocol GlanceStore: Sendable {
    func load() async throws -> Glance
    func save(_ glance: Glance) async throws
}

public struct NetworkPath: Hashable, Sendable {
    public var isSatisfied: Bool
    public var interfaces: [String]

    public init(isSatisfied: Bool, interfaces: [String]) {
        self.isSatisfied = isSatisfied
        self.interfaces = interfaces
    }
}

public protocol NetworkPaths: Sendable {
    func changes() -> AsyncStream<NetworkPath>
}

public struct TerminalRoute: Sendable {
    // The bytes of one SSH connection.
    public var socket: any ScreenChannel
    public var userName: String
    public var hostName: String?
    // The only keys the machine may show, as in known_hosts without the name.
    public var hostKeys: [String]

    public init(socket: any ScreenChannel, userName: String, hostName: String? = nil, hostKeys: [String]) {
        self.socket = socket
        self.userName = userName
        self.hostName = hostName
        self.hostKeys = hostKeys
    }
}

// Opens shells with this device's SSH key.
public protocol ShellOpening: Sendable {
    // As in authorized_keys.
    func publicKey() async throws(KeyFailure) -> String
    func open(_ route: TerminalRoute, size: TerminalSize) async throws(ShellFailure) -> any Shell
}

public protocol Shell: Sendable {
    // What it printed next, for one reader. Nothing more is asked of the machine while nobody reads.
    func read() async throws(ShellEnd) -> Data
    // In the order of the calls. Nothing waits for the network here.
    func write(_ data: Data)
    func resize(_ size: TerminalSize)
    func close()
}
