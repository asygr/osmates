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
