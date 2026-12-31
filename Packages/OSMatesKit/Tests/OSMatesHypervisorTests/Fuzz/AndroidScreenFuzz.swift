import Foundation
import OSMatesDomain
import OSMatesTesting

@testable import OSMatesHypervisor

// `android-screen`: what an Android guest writes on its kernel's console, in any pieces, and the turn of the last whole
// line that names one of the scanout's own shape (ADR-0296).
enum AndroidScreenFuzz {
    enum Operation: Int, CaseIterable {
        case write, line, reset
    }

    static let panel = (width: 1080, height: 2400)
    static let stamp = "[   11.417690][ T1724] GceEventReporter: VIRTUAL_DEVICE_SCREEN_CHANGED "

    static func line(_ turn: ScreenTurn) -> String {
        let size = turn.turned(panel)
        return stamp + "width=\(size.width) height=\(size.height) dpi=420 rotation=\(turn.rawValue)\r\n"
    }

    // The lines it takes, as a pattern: a second reading to hold the first against.
    static func turn(in line: ArraySlice<UInt8>) -> ScreenTurn? {
        let number = "(0|[1-9][0-9]{0,4})"
        let pattern =
            "\\[[0-9.\\[\\] TC]*\\] GceEventReporter: VIRTUAL_DEVICE_SCREEN_CHANGED "
            + "width=\(number) height=\(number) dpi=\(number) rotation=\(number)\r?"
        guard line.count <= AndroidScreen.longestLine, line.allSatisfy({ $0 < 0x80 }),
            let match = try? Regex(pattern).wholeMatch(in: String(decoding: line, as: UTF8.self))
        else { return nil }
        let values = [1, 2, 4].compactMap { match.output[$0].substring.flatMap { Int($0) } }
        return ScreenTurn(rawValue: values[2]).flatMap { $0.turned(panel) == (values[0], values[1]) ? $0 : nil }
    }

    static let target = FuzzTarget(
        name: "android-screen", maximumSize: 4096,
        tokens: [
            stamp, "width=1080 ", "width=2400 ", "height=1080 ", "height=2400 ", "dpi=420 ", "rotation=0",
            "rotation=90",
            "rotation=180", "rotation=270", "\r\n", "\n",
        ].map { Array($0.utf8) }, seeds: seeds
    ) { bytes in
        var input = FuzzInput(bytes)
        let screen = AndroidScreen(interval: .zero, panel: { panel }, turned: { _ in })
        var pending: [UInt8] = []
        var expected = ScreenTurn.none
        func write(_ bytes: [UInt8]) {
            bytes.withUnsafeBytes { screen.read($0) }
            pending += bytes
            while let end = pending.firstIndex(of: UInt8(ascii: "\n")) {
                expected = turn(in: pending[..<end]) ?? expected
                pending.removeFirst(end + 1)
            }
        }
        while !input.isExhausted {
            switch Operation.allCases[input.choice(Operation.allCases.count)] {
            case .write:
                write(input.bytes(upTo: 256))
            case .line:
                let whole = Array(line(ScreenTurn.allCases[input.choice(4)]).utf8)
                write(Array(whole.prefix(input.choice(whole.count + 1))))
            case .reset:
                screen.reset()
                pending = []
                expected = .none
            }
        }
        let deadline = ContinuousClock.now + .seconds(3)
        while screen.turn != expected {
            guard ContinuousClock.now < deadline else {
                fatalError("android-screen: \(screen.turn) where the guest said \(expected)")
            }
            usleep(100)
        }
    }

    static var seeds: [FuzzSeed] {
        func step(_ program: inout FuzzProgram, _ operation: Operation) {
            program.choice(operation.rawValue, of: Operation.allCases.count)
        }
        // A turn whole, one in two writes, one of a size it doesn't have, and a restart.
        var guest = FuzzProgram()
        step(&guest, .write)
        guest.bytes(Array("[    5.523761][ T1755] GceEventReporter: VIRTUAL_DEVICE_BOOT_STARTED\r\n".utf8))
        step(&guest, .write)
        guest.bytes(Array(line(.quarter).utf8))
        let half = Array(line(.half).utf8)
        step(&guest, .write)
        guest.bytes(Array(half[..<90]))
        step(&guest, .write)
        guest.bytes(Array(half[90...]))
        step(&guest, .write)
        guest.bytes(Array((stamp + "width=1080 height=2400 dpi=420 rotation=90\n").utf8))
        step(&guest, .reset)
        step(&guest, .line)
        guest.choice(3, of: 4)
        let last = line(.threeQuarters).utf8.count
        guest.choice(last, of: last + 1)
        return [FuzzSeed("guest", guest.bytes)]
    }
}
