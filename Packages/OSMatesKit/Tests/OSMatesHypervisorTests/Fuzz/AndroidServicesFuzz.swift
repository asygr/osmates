import Foundation
import OSMatesTesting
import Synchronization

@testable import OSMatesHypervisor

// `android-services`: what the bootloader and Android write on the ports the host answers on (ADR-0296).
enum AndroidServicesFuzz {
    enum Operation: Int, CaseIterable {
        case request, bytes, reset, restore
    }

    static let answering: [AndroidConsole] = [.oemLock, .sensorsControl]
    static let list = Array("list-sensors".utf8)

    // The requests a port reads, as the image's services frame them, and how many it answers.
    struct Port {
        let console: AndroidConsole
        var pending: [UInt8] = []
        var answers = 0

        mutating func read(_ bytes: [UInt8]) {
            pending += bytes
            while pending.count >= 8 {
                let command = Self.word(pending[0..<4])
                let size = Int(Self.word(pending[4..<8]))
                let accepts = console == .oemLock ? command < 4 && size <= 1 : command < 1 << 31 && size <= 256
                guard accepts else {
                    pending = []
                    return
                }
                guard pending.count >= 8 + size else { return }
                if console == .oemLock || pending[8..<8 + size].starts(with: list) { answers += 1 }
                pending.removeFirst(8 + size)
            }
        }

        static func word(_ bytes: ArraySlice<UInt8>) -> UInt32 {
            bytes.reversed().reduce(0) { $0 << 8 | UInt32($1) }
        }
    }

    // Answers come on a queue of each service's.
    final class Answers: Sendable {
        private let received = Mutex<[AndroidConsole: Int]>([:])
        private let arrived = DispatchSemaphore(value: 0)

        func take(_ console: AndroidConsole, _ data: Data) {
            var bytes = Array(data)
            var count = 0
            while !bytes.isEmpty {
                guard bytes.count >= 8, bytes[3] & 0x80 != 0,
                    bytes.count >= 8 + Int(Port.word(bytes[4..<8]))
                else { fatalError("android-services: an answer without its frame on \(console)") }
                let payload = bytes[8..<8 + Int(Port.word(bytes[4..<8]))]
                guard console != .oemLock || payload == [0] || payload == [1] else {
                    fatalError("android-services: an OEM lock's answer that is no flag")
                }
                bytes.removeFirst(8 + payload.count)
                count += 1
            }
            received.withLock { $0[console, default: 0] += count }
            arrived.signal()
        }

        func wait(for count: Int, on console: AndroidConsole) {
            let deadline = DispatchTime.now() + .seconds(3)
            while received.withLock({ $0[console, default: 0] }) < count {
                guard arrived.wait(timeout: deadline) == .success else {
                    fatalError("android-services: \(console) left requests without an answer")
                }
            }
            let answers = received.withLock { $0[console, default: 0] }
            guard answers == count else {
                fatalError("android-services: \(console) answered \(count) requests \(answers) times")
            }
        }
    }

    static let target = FuzzTarget(
        name: "android-services", maximumSize: 4096, words: [1, 2, 3, 12, 256, 257, 1 << 31, 0xFFFF_FFFF],
        tokens: [list, Array("CMD_GET_LOCATION".utf8)], seeds: seeds
    ) { bytes in
        var input = FuzzInput(bytes)
        let answers = Answers()
        func makeServices() -> AndroidServices {
            AndroidServices(
                lock: .init(), screen: AndroidScreen(panel: { nil }, turned: { _ in }),
                reply: { answers.take($0, $1) }, report: { _, _ in })
        }
        var services = makeServices()
        defer { services.stop() }
        var ports = answering.map { Port(console: $0) }
        func write(_ bytes: [UInt8], on console: AndroidConsole) {
            guard let output = services.output(of: console) else { return }
            bytes.withUnsafeBytes { output($0) }
            if let index = answering.firstIndex(of: console) { ports[index].read(bytes) }
        }
        while !input.isExhausted {
            switch Operation.allCases[input.choice(Operation.allCases.count)] {
            case .request:
                if input.flag() {
                    let before = services.saved.lock
                    let value: [UInt8] = input.flag() ? [input.byte()] : []
                    write(AML.bytes(UInt32(input.choice(5))) + AML.bytes(UInt32(value.count)) + value, on: .oemLock)
                    // At most one request that sets a field ends within nine bytes.
                    guard
                        !before.isLocked || services.saved.lock.isLocked
                            || (before.allowedByCarrier && before.allowedByDevice)
                    else { fatalError("android-services: unlocked without both permissions") }
                } else {
                    let payload = input.flag() ? list : input.bytes(upTo: 300)
                    write(
                        AML.bytes(UInt32(input.byte())) + AML.bytes(UInt32(payload.count)) + payload,
                        on: .sensorsControl)
                }
            case .bytes:
                let console = AndroidConsole.allCases[input.choice(AndroidConsole.allCases.count)]
                write(input.bytes(upTo: 1024), on: console)
            case .reset:
                services.reset()
                for index in ports.indices { ports[index].pending = [] }
            case .restore:
                let saved = services.saved
                services.stop()
                services = makeServices()
                services.restore(saved)
                guard services.saved == saved else { fatalError("android-services: a state that did not come back") }
                for index in ports.indices { ports[index].pending = [] }
            }
        }
        for port in ports { answers.wait(for: port.answers, on: port.console) }
    }

    static var seeds: [FuzzSeed] {
        func lock(_ program: inout FuzzProgram, field: Int, value: UInt8? = nil) {
            program.choice(Operation.request.rawValue, of: Operation.allCases.count)
            program.flag(true)
            program.flag(value != nil)
            if let value { program.byte(value) }
            program.choice(field, of: 5)
        }
        func bytes(_ program: inout FuzzProgram, _ console: AndroidConsole, _ bytes: [UInt8]) {
            program.choice(Operation.bytes.rawValue, of: Operation.allCases.count)
            program.choice(AndroidConsole.allCases.firstIndex(of: console) ?? 0, of: AndroidConsole.allCases.count)
            program.bytes(bytes)
        }

        // The bootloader reads the lock, the guest is refused an unlock, permits it, unlocks, and is restored.
        var oemLock = FuzzProgram()
        lock(&oemLock, field: 3)
        lock(&oemLock, field: 3, value: 0)
        lock(&oemLock, field: 1, value: 1)
        lock(&oemLock, field: 2)
        lock(&oemLock, field: 3, value: 0)
        oemLock.choice(Operation.restore.rawValue, of: Operation.allCases.count)
        lock(&oemLock, field: 4)
        lock(&oemLock, field: 3)

        // The sensor service asks which sensors there are, once whole and once in two writes.
        var sensors = FuzzProgram()
        sensors.choice(Operation.request.rawValue, of: Operation.allCases.count)
        sensors.flag(false)
        sensors.flag(true)
        sensors.byte(1)
        let request = AML.bytes(UInt32(1)) + AML.bytes(UInt32(list.count)) + list
        bytes(&sensors, .sensorsControl, Array(request[..<5]))
        bytes(&sensors, .sensorsControl, Array(request[5...]))
        sensors.choice(Operation.reset.rawValue, of: Operation.allCases.count)
        bytes(&sensors, .sensorsControl, AML.bytes(UInt32(1)) + AML.bytes(UInt32(257)))

        // The location service's request, once in two writes and once after an answer the guest echoes.
        var location = FuzzProgram()
        bytes(&location, .location, Array("CMD_GET_LOCATION".utf8))
        bytes(&location, .location, Array("CMD_GET_".utf8))
        bytes(&location, .location, Array("LOCATION".utf8))
        bytes(&location, .location, Array("Fix,GPS,1\r\nCMD_GET_LOCATION".utf8))
        return [
            FuzzSeed("oem-lock", oemLock.bytes), FuzzSeed("sensors", sensors.bytes),
            FuzzSeed("location", location.bytes),
        ]
    }
}
