import Foundation
import OSMatesRemoteProtocol
import Synchronization

// What the Mac asked a person to confirm: each entry is for one caller and one request, works once and lives 2 minutes.
final class Confirmations: Sendable {
    private struct Entry {
        var name: String
        var caller: String
        var request: Data
        var end: Date
        var isConfirmed = false
    }

    static let lifetime: TimeInterval = 120

    private let limit: Int
    private let isLimitPerCaller: Bool
    private let now: @Sendable () -> Date
    // The oldest first.
    private let entries = Mutex<[Entry]>([])

    init(limit: Int, isLimitPerCaller: Bool, now: @escaping @Sendable () -> Date) {
        self.limit = limit
        self.isLimitPerCaller = isLimitPerCaller
        self.now = now
    }

    func ask(_ caller: Caller, about request: Data) -> String {
        let name = Data.random(32).base64URL
        let now = now()
        entries.withLock { entries in
            entries.removeAll { $0.end <= now }
            let counted = entries.filter { !isLimitPerCaller || $0.caller == caller.id }
            if counted.count >= limit, let oldest = counted.first { entries.removeAll { $0.name == oldest.name } }
            entries.append(
                Entry(name: name, caller: caller.id, request: request, end: now + Self.lifetime))
        }
        return name
    }

    // Takes the entry whatever it was for, so that one nonce gets one try.
    func take(_ name: String, by caller: Caller, for request: Data) -> Bool {
        let now = now()
        return entries.withLock { entries in
            guard let index = entries.firstIndex(where: { $0.name == name }) else { return false }
            let entry = entries.remove(at: index)
            return entry.caller == caller.id && entry.request == request && now < entry.end
        }
    }

    // A browser's passkey confirms the entry first, and the request it was for takes it.
    func confirm(_ name: String, by caller: Caller) -> Bool {
        let now = now()
        return entries.withLock { entries in
            guard let index = entries.firstIndex(where: { $0.name == name && $0.caller == caller.id }),
                now < entries[index].end
            else { return false }
            entries[index].isConfirmed = true
            return true
        }
    }

    func takeConfirmed(by caller: Caller, for request: Data) -> Bool {
        let now = now()
        return entries.withLock { entries in
            guard
                let index = entries.firstIndex(where: {
                    $0.isConfirmed && $0.caller == caller.id && $0.request == request && now < $0.end
                })
            else { return false }
            entries.remove(at: index)
            return true
        }
    }
}

extension Data {
    static func random(_ count: Int) -> Data { Data((0..<count).map { _ in UInt8.random(in: .min ... .max) }) }
}
