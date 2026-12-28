import Foundation
import OSMatesDomain
import OSMatesTesting
import Synchronization

@testable import OSMatesHypervisor

// `android-location`: what Android's GNSS service writes, in any pieces, and one fix for each write that ends a
// command while there is a place to give (ADR-0296).
enum AndroidLocationFuzz {
    enum Operation: Int, CaseIterable {
        case write, command, place, reset
    }

    static let command = Array("CMD_GET_LOCATION".utf8)

    // Fixes come on the service's queue.
    final class Fixes: Sendable {
        private let count = Mutex(0)
        private let arrived = DispatchSemaphore(value: 0)

        func take(_ data: Data) {
            let text = String(decoding: data, as: UTF8.self)
            guard text.hasPrefix("Fix,GPS,"), text.hasSuffix("\n\n\n\n"), text.split(separator: ",").count == 12 else {
                fatalError("android-location: an answer that is no fix")
            }
            count.withLock { $0 += 1 }
            arrived.signal()
        }

        func wait(for expected: Int) {
            let deadline = DispatchTime.now() + .seconds(3)
            while count.withLock({ $0 }) < expected {
                guard arrived.wait(timeout: deadline) == .success else {
                    fatalError("android-location: a command without its fix")
                }
            }
            guard count.withLock({ $0 }) == expected else { fatalError("android-location: a fix nobody asked for") }
        }
    }

    static let target = FuzzTarget(
        name: "android-location", maximumSize: 4096, tokens: [command], seeds: seeds
    ) { bytes in
        var input = FuzzInput(bytes)
        let fixes = Fixes()
        let service = AndroidLocationService(place: nil, reply: { fixes.take($0) })
        var place: MachineLocation?
        // What came since the last command, and the writes that should have a fix.
        var pending: [UInt8] = []
        var expected = 0
        func write(_ bytes: [UInt8]) {
            bytes.withUnsafeBytes { service.read($0) }
            var asks = false
            for byte in bytes {
                pending.append(byte)
                if pending.suffix(command.count) == command[...] {
                    asks = true
                    pending = []
                }
            }
            if asks, place != nil { expected += 1 }
        }
        while !input.isExhausted {
            switch Operation.allCases[input.choice(Operation.allCases.count)] {
            case .write:
                write(input.bytes(upTo: 256))
            case .command:
                write(Array(command.prefix(input.choice(command.count + 1))))
            case .place:
                let latitude = Double(bitPattern: input.integer(UInt64.self))
                let longitude = Double(input.integer(Int16.self)) / 100
                let given = MachineLocation.place(latitude: latitude, longitude: longitude)
                place = (try? given.validate()) == nil ? nil : given
                service.set(place)
            case .reset:
                service.reset()
                pending = []
            }
        }
        fixes.wait(for: expected)
    }

    static var seeds: [FuzzSeed] {
        func step(_ program: inout FuzzProgram, _ operation: Operation) {
            program.choice(operation.rawValue, of: Operation.allCases.count)
        }
        // The guest asks without a place, then with one, in two writes, after its own echo and after a reset.
        var guest = FuzzProgram()
        step(&guest, .write)
        guest.bytes(command)
        step(&guest, .place)
        guest.integer((10.7769).bitPattern)
        guest.integer(Int16(10670))
        step(&guest, .command)
        guest.choice(command.count, of: command.count + 1)
        step(&guest, .write)
        guest.bytes(Array(command[..<8]))
        step(&guest, .write)
        guest.bytes(Array(command[8...]))
        step(&guest, .write)
        guest.bytes(Array("Fix,GPS,1\r\n".utf8) + command + command)
        step(&guest, .command)
        guest.choice(8, of: command.count + 1)
        step(&guest, .reset)
        step(&guest, .write)
        guest.bytes(Array(command[8...]))
        return [FuzzSeed("guest", guest.bytes)]
    }
}
