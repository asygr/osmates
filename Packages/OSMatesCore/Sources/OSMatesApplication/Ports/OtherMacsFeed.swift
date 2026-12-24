import Foundation
import OSMatesDomain

// Another Mac as the library shows it.
public struct OtherMac: Hashable, Sendable, Identifiable {
    public var id: RemoteDeviceID
    public var name: String
    public var isReachable: Bool
    public var machines: [RemoteMachine]
    public var problem: Explanation?
    // Those this version can show in full, open ones and those that ended lately.
    public var questions: [ApprovalRequest]

    public init(
        id: RemoteDeviceID, name: String, isReachable: Bool, machines: [RemoteMachine] = [],
        problem: Explanation? = nil, questions: [ApprovalRequest] = []
    ) {
        self.id = id
        self.name = name
        self.isReachable = isReachable
        self.machines = machines
        self.problem = problem
        self.questions = questions
    }
}

// The Macs this one is a device of, each kept connected, and what a person here asks of them.
public protocol OtherMacsFeed: Sendable {
    // The whole list at each change. For one reader.
    func macs() -> AsyncStream<[OtherMac]>
    func answer(_ question: ApprovalID, on mac: RemoteDeviceID, with answer: ApprovalAnswer) async throws
    func control(_ change: PersonControl, of machine: VirtualMachineID, on mac: RemoteDeviceID) async throws
    func sessionUndo(of machine: VirtualMachineID, on mac: RemoteDeviceID) async throws -> RemoteSessionUndo?
    // False when the session's snapshot is another one now.
    func undoSession(of machine: VirtualMachineID, on mac: RemoteDeviceID, expecting snapshot: UUID) async throws
        -> Bool
    // With the password that Mac keeps. `locked` when the person sees the lock screen.
    func signIn(_ machine: VirtualMachineID, on mac: RemoteDeviceID, locked: Bool) async throws -> Verification.Status
    func power(_ action: RemoteMachinePower, of machine: VirtualMachineID, on mac: RemoteDeviceID) async throws
}

// This Mac asks another to be its device: both show six digits, and a person compares them.
public protocol OtherMacPairing: Sendable {
    // By a name or an address, or as Bonjour announces the Mac.
    func ask(_ address: String) async throws -> any OtherMacConversation
}

public protocol OtherMacConversation: Sendable {
    var digits: String { get }
    // Once the person here saw the same digits: waits for the other Mac's answer, and keeps the pairing.
    func finish() async throws -> DeviceReference
    func cancel() async
}
