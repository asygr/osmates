import OSMatesMobileApplication
import OSMatesMobileDevice
import OSMatesMobileDomain
import OSMatesRemoteProtocol

public struct MacConnector: MacConnecting {
    private let keys: any DeviceKeys
    private let agent: UserAgent

    public init(keys: any DeviceKeys, agent: UserAgent) {
        self.keys = keys
        self.agent = agent
    }

    public func connect(to mac: PairedMac) async throws(MacFailure) -> MacConnection {
        let identity: TLSIdentity
        do { identity = try await keys.tls() } catch { throw .keys(error) }
        let race = MacRace(identity: identity, agent: agent, confirmation: await confirmation(for: mac))
        let winner = try await race.first(of: mac.addresses, pin: mac.pin)
        let link = RemoteMacLink(client: winner.client, mac: mac, session: winner.session, address: winner.address)
        do {
            // Anyone gets a hello. This answer says that the Mac still knows this device.
            return MacConnection(link: link, address: winner.address, details: try await link.details())
        } catch {
            link.close()
            throw error
        }
    }

    // Reading works without that key, and the Mac says so to a request that needs it.
    private func confirmation(for mac: PairedMac) async -> ConfirmationMiddleware? {
        guard let key = try? await keys.confirmationKey() else { return nil }
        return ConfirmationMiddleware(macID: mac.id, keyID: key.publicKey.thumbprint, sign: key.sign)
    }
}
