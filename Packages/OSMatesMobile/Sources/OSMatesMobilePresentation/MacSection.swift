import Foundation
import OSMatesMobileDomain

// What stands above a Mac's machines when it can't be used now.
public enum MacNotice: Hashable, Sendable {
    case noNetwork
    case localNetworkOff
    // It answered over a VPN before.
    case vpnNeeded
    case unreachable
    case otherComputer
    case removed
    case maybeRemoved
    case updateMac
    case updateApp
    case keysGone
    case keysUnavailable
    case refused(MacProblem)

    public enum Action: Hashable, Sendable { case tryAgain, addAgain, openSettings, manageMacs }

    public init(_ failure: MacFailure, mac: PairedMac) {
        self =
            switch failure {
            case .noNetwork: .noNetwork
            case .localNetworkDenied: .localNetworkOff
            case .unreachable, .endedAfterKey: mac.lastAddress?.kind.isVPN == true ? .vpnNeeded : .unreachable
            case .otherComputer: .otherComputer
            case .maybeRemoved: .maybeRemoved
            case .removed: .removed
            case .macTooOld: .updateMac
            case .appTooOld: .updateApp
            case .keys(.lost): .keysGone
            case .keys, .cannotConfirm: .keysUnavailable
            case .refused(let problem): .refused(problem)
            }
    }

    public var action: Action {
        switch self {
        case .localNetworkOff: .openSettings
        case .removed, .maybeRemoved: .addAgain
        case .keysGone: .manageMacs
        default: .tryAgain
        }
    }
}

public struct MacSection: Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var notice: MacNotice?
    // A try is under way.
    public var isConnecting: Bool
    // Nil until the first read, while there is hope of one.
    public var machines: [MachineSummary]?
    // Not there yet. A search is for machines.
    public var creations: [Creation]
    // When the machines were read, until they are read over a new connection.
    public var staleSince: Date?
    // What an agent does is said only while the Mac says it.
    public var isStale: Bool

    public init(_ snapshot: MacSnapshot, search: String = "") {
        id = snapshot.id
        name = snapshot.mac.name
        notice = snapshot.state.failure.map { MacNotice($0, mac: snapshot.mac) }
        isConnecting = if case .connecting = snapshot.state { true } else { false }
        let words = search.trimmingCharacters(in: .whitespaces)
        machines = snapshot.machines?.filter { machine in
            words.isEmpty || machine.name.localizedStandardContains(words)
                || machine.systemTitle?.localizedStandardContains(words) == true
        }
        creations = words.isEmpty ? snapshot.creations.filter { $0.state != .done } : []
        isStale = !snapshot.isCurrent
        staleSince = isStale && snapshot.machines != nil ? snapshot.readAt : nil
    }
}
