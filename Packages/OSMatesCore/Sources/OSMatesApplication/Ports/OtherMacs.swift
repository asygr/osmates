import Foundation
import OSMatesDomain

public enum ArrivalState: Hashable, Sendable {
    case running(JobProgress?)
    case taken
    // It restarted, and no longer knows the job.
    case forgotten
    case failed(Explanation)
}

// The Macs this one can send a machine to, over the remote API (docs/remote-protocol.md section 10).
public protocol OtherMacs: Sendable {
    // Each with why it takes none now.
    func targets() async throws -> [ServedMoveTarget]
    // The other Mac's job. The same key gets the same job, however often it is asked.
    func ask(_ mac: String, toTake arrival: MachineArrival, key: UUID) async throws -> String
    // Waits a while for something new.
    func arrival(_ job: String, on mac: String) async throws -> ArrivalState
}

// Until this Mac is a client of other Macs' remote API.
public struct NoOtherMacs: OtherMacs {
    public init() {}

    public func targets() -> [ServedMoveTarget] { [] }

    public func ask(_ mac: String, toTake arrival: MachineArrival, key: UUID) throws -> String { throw Self.refusal }

    public func arrival(_ job: String, on mac: String) throws -> ArrivalState { throw Self.refusal }

    private static var refusal: ServiceError { .invalidInput("This Mac is paired with no Mac to move to.") }
}

public protocol MachineMoveStore: Sendable {
    // Empty when nothing was stored yet.
    func moves() throws -> [MachineMove]
    // On permanent storage when it returns.
    func save(_ moves: [MachineMove]) throws
}
