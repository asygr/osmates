import Foundation
import OSMatesDomain

// Where a roaming machine is, as the pointer this Mac kept says, with no store read (ADR-0260 point 23).
public enum RoamingPlace: Hashable, Sendable {
    case here
    // In the store, for any of its Macs to move; its disks wait here too.
    case parked
    case elsewhere(mac: String?, since: Date?)
    // A forced move took the machine to `mac`: this copy no longer starts as it.
    case fork(mac: String?)
    // A first checkpoint that hasn't ended: its disks are here, and it doesn't start until it does.
    case enabling
    // A move here whose state hasn't arrived.
    case arriving
    // A copy parked here, or left by a forced move, whose store holds no pointer for it: it doesn't start, and nothing
    // moves it here.
    case missing(store: String)
    // It roams, and osmatesd gave no status: this Mac's keys or its record of the store didn't read.
    case unknown

    // Nil for a machine that doesn't roam.
    public init?(_ roaming: MachineRoaming?, status: RoamingMachineStatus?) {
        guard roaming != nil else { return nil }
        self = status.map(Self.init) ?? .unknown
    }

    public init(_ status: RoamingMachineStatus) {
        self =
            switch status.place {
            case .thisMac: .here
            case .parked: .parked
            case .anotherMac: .elsewhere(mac: status.macName, since: status.checkpointAt)
            case .fork: .fork(mac: status.macName)
            case .enabling: .enabling
            case .moving: .arriving
            case .missing: .missing(store: status.store)
            }
    }

    // Not on this Mac: it neither runs nor changes here.
    public var isAway: Bool {
        switch self {
        case .enabling, .parked, .elsewhere, .fork, .arriving, .missing: true
        case .here, .unknown: false
        }
    }

    // `roam move-here` brings it, or goes on with a move that stopped (ADR-0260 point 12).
    public var movesHere: Bool {
        switch self {
        case .parked, .elsewhere, .fork, .arriving: true
        case .here, .enabling, .missing, .unknown: false
        }
    }

    // `roam disable`, with the store or on this Mac alone, ends roaming only where the disks are the machine's.
    public var stopsRoaming: Bool {
        self == .here || self == .enabling
    }
}
