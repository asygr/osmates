import Foundation
import OSMatesApplication
import OSMatesDomain
import Observation

// This Mac asks another to be its device (ADR-0279).
@MainActor
@Observable
public final class PairingModel {
    public enum Joining: Hashable, Sendable {
        case connecting
        // Both Macs show the digits, and the person compares them.
        case compare(digits: String)
        // The digits are the same here; the other Mac still asks its person.
        case allowing
        case kept(name: String)
        case failed(Explanation)
    }

    public private(set) var joining: Joining?
    @ObservationIgnored private let pairing: any OtherMacPairing
    @ObservationIgnored private var conversation: (any OtherMacConversation)?
    // A leave or a later join makes an earlier one's answers stale.
    @ObservationIgnored private var attempt = 0

    public init(pairing: any OtherMacPairing) {
        self.pairing = pairing
    }

    // A name or an address on the person's network or VPN, or the instance Bonjour lists.
    public func join(_ address: String) async {
        leave()
        let current = attempt
        joining = .connecting
        do {
            let conversation = try await pairing.ask(address)
            guard current == attempt else { return await conversation.cancel() }
            self.conversation = conversation
            joining = .compare(digits: conversation.digits)
        } catch {
            if current == attempt { joining = .failed(Explanation(error)) }
        }
    }

    // The other Mac shows the same digits.
    public func digitsMatch() async {
        guard case .compare = joining, let conversation else { return }
        let current = attempt
        joining = .allowing
        do {
            let mac = try await conversation.finish()
            guard current == attempt else { return }
            joining = .kept(name: mac.name)
        } catch {
            guard current == attempt else { return }
            joining = .failed(Explanation(error))
        }
        self.conversation = nil
    }

    public func leave() {
        attempt += 1
        if let conversation { Task { await conversation.cancel() } }
        conversation = nil
        joining = nil
    }
}
