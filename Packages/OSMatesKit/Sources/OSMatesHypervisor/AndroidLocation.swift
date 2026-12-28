import Foundation
import OSMatesDomain
import Synchronization

extension MachineLocation {
    // One fix as FixLocationParser.cpp in AOSP's hardware/interfaces/gnss takes it: provider, latitude, longitude,
    // altitude, speed, accuracy in metres, bearing, time, the accuracies of speed and bearing, and the time since boot,
    // which the guest fills in. Four line ends close it.
    func fix(at time: Date) -> Data {
        switch self {
        case .place(let latitude, let longitude):
            let values = [
                "Fix", "GPS", "\(latitude)", "\(longitude)", "0.0", "0", "5.0", "0",
                "\(Int64(time.timeIntervalSince1970 * 1000))", "0", "0", "0",
            ]
            return Data("\(values.joined(separator: ","))\n\n\n\n".utf8)
        }
    }
}

// The host's side of /dev/gnss1. The guest's service writes a command with no end each time it wants a fix and waits
// 20 ms (DeviceFileReader.cpp). Its terminal echoes the answers, which hold no command. Unanswered, the guest reports a
// made-up place of its own.
final class AndroidLocationService: Sendable {
    private struct State {
        var place: MachineLocation?
        var received: [UInt8] = []
    }

    private static let command = Array("CMD_GET_LOCATION".utf8)
    private let state: Mutex<State>
    private let queue = DispatchQueue(label: "com.osmates.hypervisor.android-location", qos: .userInitiated)
    private let now: @Sendable () -> Date
    // Called off the vCPU thread that wrote, which holds the console's lock.
    private let reply: @Sendable (Data) -> Void

    init(
        place: MachineLocation?, now: @escaping @Sendable () -> Date = { .now },
        reply: @escaping @Sendable (Data) -> Void
    ) {
        state = Mutex(State(place: place))
        self.now = now
        self.reply = reply
    }

    func set(_ place: MachineLocation?) {
        state.withLock { $0.place = place }
    }

    func read(_ bytes: UnsafeRawBufferPointer) {
        let asked = state.withLock { state -> MachineLocation? in
            var asks = false
            for byte in bytes {
                state.received.append(byte)
                if state.received.count > Self.command.count { state.received.removeFirst() }
                if state.received == Self.command {
                    asks = true
                    state.received = []
                }
            }
            return asks ? state.place : nil
        }
        guard let asked else { return }
        queue.async { [now, reply] in reply(asked.fix(at: now())) }
    }

    func reset() {
        state.withLock { $0.received = [] }
    }
}
