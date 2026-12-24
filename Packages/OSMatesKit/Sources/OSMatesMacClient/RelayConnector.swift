import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesMobileApplication
import OSMatesMobileClient
import OSMatesMobileDevice
import OSMatesMobileDomain
import OSMatesRemoteAPI
import OSMatesRemoteProtocol

// This end of a socket that osmates-remoted handed over, as lines of at most the limit's bytes.
public typealias RelayLines = @Sendable (FileHandle, _ limit: Int) -> any LineChannel

// Connects the Mac's app to other Macs through osmates-remoted, which holds the key of the connection.
public struct RelayConnector: MacConnecting {
    private let macs: any KnownMacConnector
    private let keys: any OSMatesMobileDevice.DeviceKeys
    private let agent: UserAgent
    private let lines: RelayLines
    private let screen: @Sendable (FileHandle) -> any ViewChannel

    public init(
        macs: any KnownMacConnector, keys: any OSMatesMobileDevice.DeviceKeys, agent: UserAgent,
        lines: @escaping RelayLines,
        screen: @escaping @Sendable (FileHandle) -> any ViewChannel
    ) {
        self.macs = macs
        self.keys = keys
        self.agent = agent
        self.lines = lines
        self.screen = screen
    }

    public func connect(to mac: OSMatesMobileDomain.PairedMac) async throws(MacFailure) -> MacConnection {
        let socket: FileHandle
        do { socket = try await macs.connect(.requests(mac: mac.id)) } catch { throw MacFailure(error) }
        let (transport, address) = try await RelayTransport.open(lines(socket, RelayLine.longestReply))
        guard let url = URL(string: "https://\(address.text)") else {
            transport.close()
            throw .unreachable
        }
        let client = Client(
            serverURL: url, transport: transport, agent: agent, confirmation: await confirmation(for: mac))
        let link = RemoteMacLink(
            client: client, mac: mac,
            openSocket: { [macs, screen] path, _ in
                do { return RelayedScreen(screen(try await macs.connect(.screen(mac: mac.id, path: path)))) } catch {
                    throw MacFailure(error)
                }
            },
            ends: { transport.close() })
        do {
            return MacConnection(link: link, address: address, details: try await link.details())
        } catch {
            link.close()
            throw error
        }
    }

    private func confirmation(for mac: OSMatesMobileDomain.PairedMac) async -> ConfirmationMiddleware? {
        guard let key = try? await keys.confirmationKey() else { return nil }
        return ConfirmationMiddleware(macID: mac.id, keyID: key.publicKey.thumbprint, sign: key.sign)
    }
}

extension MacFailure {
    // osmatesd's or osmates-remoted's own, before there was a connection.
    init(_ error: any Error) {
        if let failure = error as? MacFailure {
            self = failure
        } else {
            let explanation = Explanation(error)
            self = .refused(
                MacProblem(
                    code: explanation.code ?? MacProblem.serviceUnavailable, title: explanation.problem.description,
                    detail: explanation.suggestion))
        }
    }
}
