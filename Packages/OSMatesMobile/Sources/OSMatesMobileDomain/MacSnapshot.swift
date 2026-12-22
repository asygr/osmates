import Foundation

public enum ConnectionState: Hashable, Sendable {
    // In the background.
    case paused
    // With why the last try failed, so the words stay while it tries again.
    case connecting(after: MacFailure?)
    case connected(MacAddress)
    case failed(MacFailure)

    public var isConnected: Bool { if case .connected = self { true } else { false } }

    public var failure: MacFailure? {
        switch self {
        case .failed(let failure), .connecting(after: let failure?): failure
        case .paused, .connecting(after: nil), .connected: nil
        }
    }
}

// A change of this means: read what is on screen again.
public struct ReadMark: Hashable, Sendable {
    public var connection: Int
    public var change: Int

    public init(connection: Int, change: Int) {
        self.connection = connection
        self.change = change
    }
}

public struct MacSnapshot: Hashable, Sendable, Identifiable {
    public var mac: PairedMac
    public var state: ConnectionState
    public var details: MacDetails?
    // Nil until the first read.
    public var machines: [MachineSummary]?
    public var readAt: Date?
    // The machines were read over the connection there is now.
    public var isCurrent = false
    public var connection = 0
    public var changes: [String: Int] = [:]

    public var id: String { mac.id }

    public init(mac: PairedMac, state: ConnectionState = .connecting(after: nil)) {
        self.mac = mac
        self.state = state
    }

    public func mark(of machineID: String) -> ReadMark {
        ReadMark(connection: connection, change: changes[machineID] ?? 0)
    }
}
