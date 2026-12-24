import Foundation
import OSMatesMobileDevice
import OSMatesMobileDomain
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import OSMatesScreenViewer
import OSMatesScreenWire
import OpenAPIRuntime

// A Mac that answered with its own key, for a process that holds this device's key and speaks for another one.
public struct ReachedMac: Sendable {
    public let address: MacAddress
    // Asks for no confirmation.
    public let client: Client
    private let session: PinnedSession

    public static func reach(
        _ mac: PairedMac, with identity: TLSIdentity, agent: UserAgent
    ) async throws(MacFailure) -> ReachedMac {
        let winner = try await MacRace(identity: identity, agent: agent).first(of: mac.addresses, pin: mac.pin)
        return ReachedMac(address: winner.address, client: winner.client, session: winner.session)
    }

    public var url: URL? { URL(string: "https://\(address.text)") }
    public var transport: any ClientTransport { PinnedTransport(session: session) }

    // The WebSocket at the path a ticket names.
    public func socket(_ path: String) async throws(MacFailure) -> any ScreenChannel {
        do { return try await session.socket(path, ScreenWire.subprotocol, at: address) } catch { throw .unreachable }
    }

    // Why a request that was sent over it got no answer, or a refusal.
    public func failure(_ error: any Error) async -> MacFailure {
        do {
            return try await RemoteFailure.catching { throw error }
        } catch {
            return MacFailure(error, on: session)
        }
    }

    public func close() { session.close() }
}
