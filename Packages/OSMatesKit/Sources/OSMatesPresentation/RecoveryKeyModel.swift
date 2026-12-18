import Foundation
import OSMatesApplication
import OSMatesDomain
import Observation

// This Mac's own recovery key, made here and shown once: osmatesd gets only its public halves (ADR-0260 point 15).
// It shows before osmatesd keeps it, and stays after a failure, which may come once some machines are sealed to it.
@MainActor
@Observable
public final class RecoveryKeyModel {
    public struct Made: Equatable, Sendable {
        public let text: String
        // Nil until osmatesd keeps the key.
        public var resealing: RecoveryKeyResealing?
    }

    public private(set) var made: Made?
    public private(set) var failure: (any Error)?
    public private(set) var isMaking = false
    @ObservationIgnored private var recipient: RecoveryRecipient?
    @ObservationIgnored private let service: any TPMKeyService

    public init(service: any TPMKeyService) {
        self.service = service
    }

    // Again after a failure, with the same key.
    public func create() async {
        guard !isMaking, made?.resealing == nil else { return }
        isMaking = true
        defer { isMaking = false }
        failure = nil
        if recipient == nil {
            let secret = RecoveryKey.makeSecret()
            guard let key = RecoveryKey(secret) else { return }
            recipient = RecoveryRecipient(key)
            made = Made(text: RecoveryKey.text(of: secret))
        }
        guard let recipient else { return }
        do {
            made?.resealing = try await service.createRecoveryKey(recipient)
        } catch {
            failure = error
        }
    }

    // Not Now: osmatesd offers it again only at another occasion, and Settings > General at any time.
    public func skip() async {
        try? await service.dismissRecoveryKeyOffer()
    }

    // The key leaves the app once its sheet closes.
    public func close() {
        made = nil
        failure = nil
        recipient = nil
    }
}
