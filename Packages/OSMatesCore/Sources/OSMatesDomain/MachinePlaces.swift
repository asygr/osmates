import Foundation

// Virtualization.framework's limit counts every app's macOS machines and documents no number; macOS' license allows
// two, and OSMates counts its own (ADR-0104).
public enum MacOSSlots {
    public static let count = 2
}

// What holds one of the framework's macOS places: a macOS machine from its worker's launch until it reports stopped,
// failed or suspended. A stopped machine's window let go of its machine (ADR-0048), and a suspended one ran out of its
// worker. A worker that ends with its machine still starting holds it until it exits (ADR-0078).
public enum MachinePlaces {
    public static func holdsOne(state: VirtualMachineState, endingWorkerRuns: Bool) -> Bool {
        endingWorkerRuns || !state.isFinal
    }
}

// A macOS start that waits in osmatesd's line for one of the macOS machines that hold a place to stop (ADR-0104).
public struct StartWait: Codable, Hashable, Sendable, Worded, HostTextConvertible {
    public var running: [String]
    // 1 for the first in line.
    public var place: Int
    public var since: Date

    public init(running: [String], place: Int, since: Date = .now) {
        self.running = running
        self.place = place
        self.since = since
    }

    public var text: HostText { HostText(host: description) }

    public func description(in words: Wording) -> String {
        let wait =
            running.isEmpty
            ? words("Waiting for a macOS machine to stop: Apple Virtualization runs at most two macOS machines at once")
            : words(
                """
                Waiting for \(words.alternatives(running)) to stop: Apple Virtualization runs at most two macOS \
                machines at once
                """)
        return inLine(wait, in: words)
    }

    // "waiting for mac1 or mac2 to stop, second in line", as the command line's and an agent's lists show it.
    public var summary: String {
        let names = running.isEmpty ? "a macOS machine" : Wording.english.alternatives(running)
        return inLine("waiting for \(names) to stop", in: .english)
    }

    private func inLine(_ wait: String, in words: Wording) -> String {
        switch place {
        case ...1: wait
        case 2: words("\(wait), second in line")
        case 3: words("\(wait), third in line")
        case 4: words("\(wait), fourth in line")
        case 5: words("\(wait), fifth in line")
        default: words("\(wait), number \(place) in line")
        }
    }
}
