import Foundation

// A machine's watchdog, off by default (ADR-0158).
public enum Watchdog {
    public static let silence = Duration.seconds(180)
    // The worker reports the agent lost 10 seconds into a silence (ADR-0071 point 4).
    public static let afterLoss = Duration.seconds(170)
    public static let restartsPerHour = 3
    public static let hour: TimeInterval = 60 * 60
    // osmatesd's record of each machine's restarts in the hour, in ~/Library/Application Support/OSMates.
    public static let record = "watchdog-restarts.json"

    public static let temporaryRefusal = temporaryRefusal(in: .english)

    public static func temporaryRefusal(in words: Wording) -> String {
        words("A temporary machine is deleted when it stops, so its watchdog can't start it again.")
    }

    public static func leftStopped(name: String) -> Explanation {
        Explanation(.watchdogLeftStopped(machine: name))
    }

    public static func notStarted(name: String, _ failure: Explanation) -> Explanation {
        Explanation(.watchdogDidNotStart(machine: name, failure))
    }
}

// The watchdog's restarts of one machine in the hour before now.
public struct WatchdogRestarts: Codable, Hashable, Sendable {
    public private(set) var dates: [Date] = []

    public init(dates: [Date] = []) {
        self.dates = dates
    }

    // None left in the hour before now.
    public func isOver(at now: Date) -> Bool {
        dates.allSatisfy { now.timeIntervalSince($0) >= Watchdog.hour }
    }

    // The restart's number in the hour, or nil for a fourth time, which stops the machine instead.
    public mutating func take(at now: Date) -> Int? {
        dates.removeAll { now.timeIntervalSince($0) >= Watchdog.hour }
        guard dates.count < Watchdog.restartsPerHour else { return nil }
        dates.append(now)
        return dates.count
    }

    // A restart refused before its stop is none.
    public mutating func forget(_ date: Date) {
        dates.removeAll { $0 == date }
    }
}
