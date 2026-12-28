import Foundation
import Synchronization

// A place that stays put, for the guest's GNSS service.
struct AndroidLocation: Equatable, Sendable {
    let latitude: Double
    let longitude: Double
    let altitude: Double
    // Metres, at 68 % confidence.
    let accuracy: Double

    init?(latitude: Double, longitude: Double, altitude: Double = 0, accuracy: Double = 5) {
        guard (-90...90).contains(latitude), (-180...180).contains(longitude), (-1000...100_000).contains(altitude),
            (0.1...100_000).contains(accuracy)
        else { return nil }
        self.latitude = latitude
        self.longitude = longitude
        self.altitude = altitude
        self.accuracy = accuracy
    }

    // One fix as FixLocationParser.cpp in AOSP's hardware/interfaces/gnss takes it: provider, latitude, longitude,
    // altitude, speed, accuracy, bearing, time, the accuracies of speed and bearing, and the time since boot, which the
    // guest fills in. Four line ends close it.
    func fix(at time: Date) -> Data {
        let values = [
            "Fix", "GPS", "\(latitude)", "\(longitude)", "\(altitude)", "0", "\(accuracy)", "0",
            "\(Int64(time.timeIntervalSince1970 * 1000))", "0", "0", "0",
        ]
        return Data("\(values.joined(separator: ","))\n\n\n\n".utf8)
    }
}

// The host's side of /dev/gnss1. The guest's service writes a command with no end each time it wants a fix and waits
// 20 ms (DeviceFileReader.cpp). Its terminal echoes the answers, which hold no command. Unanswered, the guest reports a
// made-up place of its own.
final class AndroidLocationService: Sendable {
    private struct State {
        var place: AndroidLocation?
        var received: [UInt8] = []
    }

    private static let command = Array("CMD_GET_LOCATION".utf8)
    private let state: Mutex<State>
    private let queue = DispatchQueue(label: "com.osmates.hypervisor.android-location", qos: .userInitiated)
    private let now: @Sendable () -> Date
    // Called off the vCPU thread that wrote, which holds the console's lock.
    private let reply: @Sendable (Data) -> Void

    init(
        place: AndroidLocation?, now: @escaping @Sendable () -> Date = { .now },
        reply: @escaping @Sendable (Data) -> Void
    ) {
        state = Mutex(State(place: place))
        self.now = now
        self.reply = reply
    }

    func set(_ place: AndroidLocation?) {
        state.withLock { $0.place = place }
    }

    func read(_ bytes: UnsafeRawBufferPointer) {
        let asked = state.withLock { state -> AndroidLocation? in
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
