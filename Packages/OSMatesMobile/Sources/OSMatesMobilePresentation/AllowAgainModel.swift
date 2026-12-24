import OSMatesMobileApplication
import OSMatesMobileDomain
import Observation

// Asks a Mac to take this device's new key, after its passcode was turned off and on.
@Observable
public final class AllowAgainModel: Identifiable {
    public enum Phase: Hashable, Sendable {
        case asking, allowed
        case failed(PairingFailure)
    }

    public private(set) var phase = Phase.asking
    public let mac: PairedMac
    private let makePairing: () -> MacPairing
    private var pairing: MacPairing?

    init(mac: PairedMac, makePairing: @escaping () -> MacPairing) {
        self.mac = mac
        self.makePairing = makePairing
    }

    public func ask() async {
        phase = .asking
        let pairing = makePairing()
        self.pairing = pairing
        do throws(PairingFailure) {
            _ = try await pairing.ask(.again(mac))
            _ = try await pairing.added()
            phase = .allowed
        } catch {
            guard !Task.isCancelled else { return }
            phase = .failed(error)
        }
    }

    public func cancel() async { await pairing?.cancel() }
}
