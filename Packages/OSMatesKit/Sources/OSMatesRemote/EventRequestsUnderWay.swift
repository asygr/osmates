import Foundation
import OSMatesDomain
import Synchronization

// One at a time for a machine and kind, 16 in all: the Mac answers every wait of a machine and kind with one answer.
final class EventRequestsUnderWay: Sendable {
    enum Work: Hashable, Sendable {
        case signIn(String)
        case control(String, PersonControl)
        case sessionUndo(String)
        case undo(String, UUID)
        case power(String, RemoteMachinePower)

        fileprivate var slot: Slot {
            switch self {
            case .signIn(let machine): Slot(machine: machine, kind: .signIn)
            case .control(let machine, _): Slot(machine: machine, kind: .control)
            case .sessionUndo(let machine): Slot(machine: machine, kind: .sessionUndo)
            case .undo(let machine, _): Slot(machine: machine, kind: .undo)
            case .power(let machine, _): Slot(machine: machine, kind: .power)
            }
        }
    }

    enum Admission: Hashable, Sendable {
        case runs
        case answeredWithTheOneUnderWay
        case refused(String)
    }

    fileprivate struct Slot: Hashable {
        enum Kind: Hashable {
            case signIn, control, sessionUndo, undo, power
        }

        var machine: String
        var kind: Kind
    }

    static let most = 16

    private let underWay = Mutex<[Slot: Work]>([:])

    func admit(_ work: Work) -> Admission {
        underWay.withLock { underWay in
            if let running = underWay[work.slot] {
                return running == work
                    ? .answeredWithTheOneUnderWay
                    : .refused("another request of this kind for this machine is still under way")
            }
            guard underWay.count < Self.most else {
                return .refused("\(Self.most) requests are already under way")
            }
            underWay[work.slot] = work
            return .runs
        }
    }

    func end(_ work: Work) {
        underWay.withLock { _ = $0.removeValue(forKey: work.slot) }
    }
}
