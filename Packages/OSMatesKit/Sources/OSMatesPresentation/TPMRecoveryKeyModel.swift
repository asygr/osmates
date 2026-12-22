import Foundation
import OSMatesDomain
import Observation

// Use Recovery Key…'s sheet: the key typed, checked as `osmates vm authorize --recovery-key` checks it before it sends
// it, and osmatesd's answer, which stays until the next try (ADR-0260 point 16).
@MainActor
@Observable
public final class TPMRecoveryKeyModel {
    public let machine: String
    public var typed = ""
    public private(set) var failure: (any Error)?
    public private(set) var isSending = false
    @ObservationIgnored private let send: @MainActor (Data) async -> (any Error)?

    public init(machine: String, send: @escaping @MainActor (Data) async -> (any Error)?) {
        self.machine = machine
        self.send = send
    }

    public var isKey: Bool {
        RecoveryKey.secret(fromText: typed) != nil
    }

    public var isNotAKey: Bool {
        !typed.isEmpty && !isKey
    }

    // True once osmatesd took it, and the key leaves the model; after a failure it stays for another try.
    public func use() async -> Bool {
        guard !isSending, var secret = RecoveryKey.secret(fromText: typed) else { return false }
        defer { secret.resetBytes(in: secret.indices) }
        isSending = true
        defer { isSending = false }
        failure = await send(secret)
        if failure == nil {
            typed = ""
        }
        return failure == nil
    }

    public func close() {
        typed = ""
        failure = nil
    }
}
