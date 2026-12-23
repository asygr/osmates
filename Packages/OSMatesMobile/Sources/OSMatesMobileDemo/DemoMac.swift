import CryptoKit
import Foundation
import OSMatesFakeMac
import OSMatesMobileApplication
import OSMatesMobileClient
import OSMatesMobileDevice
import OSMatesMobileDomain
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import OpenAPIRuntime

// A Mac inside the app, for people without one and for App Review. The app talks to it with the same client.
public struct DemoMac: Sendable {
    public let mac: FakeMac
    private let name: String
    private let agent: UserAgent
    private let confirmation: ConfirmationMiddleware

    // `confirm` asks the person as a real Mac's key would, with the words for this request.
    public init(
        name: String, agent: UserAgent, pace: Duration = .milliseconds(400),
        confirm: @escaping @Sendable (String) async throws -> Void
    ) throws {
        self.name = name
        self.agent = agent
        let key = P256.Signing.PrivateKey()
        var contents = FakeContents.demo(name: name)
        contents.pace = pace
        let mac = try FakeMac(
            caller: Caller(id: Self.caller, kind: .device, confirmationKey: key.publicKey), contents: contents)
        self.mac = mac
        confirmation = ConfirmationMiddleware(macID: mac.id, keyID: key.publicKey.thumbprint) { message in
            try await confirm(Confirming.reason)
            return try key.signature(for: message).rawRepresentation
        }
    }

    public var paired: PairedMac {
        PairedMac(
            id: mac.id, name: name, pin: KeyPin(sha256: Data()), signingKey: Data(), sealingKey: Data(),
            addresses: [Self.address])
    }

    private static let caller = "demo"
    static let address = MacAddress(host: "demo.local", kind: .localName)
}

extension DemoMac: MacConnecting {
    public func connect(to mac: PairedMac) async throws(MacFailure) -> MacConnection {
        guard let url = URL(string: "https://\(Self.address.text)") else { throw .unreachable }
        let link = RemoteMacLink(
            client: Client(
                serverURL: url, transport: self.mac.transport, agent: agent, confirmation: confirmation)
        ) {
            [screens = self.mac.api.screens] path in
            guard let screen = screens.open(path, by: Self.caller) else { throw MacFailure.unreachable }
            return screen.channel
        }
        return MacConnection(link: link, address: Self.address, details: try await link.details())
    }
}

// The demo's list goes with the demo.
public actor DemoStore: MacStore {
    private var macs: [PairedMac]

    public init(_ macs: [PairedMac]) {
        self.macs = macs
    }

    public func load() -> [PairedMac] { macs }
    public func save(_ macs: [PairedMac]) { self.macs = macs }
}

// The demo is in the app, so no network change is one for it.
public struct NoPaths: NetworkPaths {
    public init() {}

    public func changes() -> AsyncStream<NetworkPath> { AsyncStream { $0.finish() } }
}

extension DemoMac {
    // A Mac on which nobody made a machine yet.
    public func empty() { mac.api.removeAllMachines() }

    public func wasAsked(for path: String) -> Bool {
        mac.transport.requests.contains { $0.path?.contains(path) == true }
    }

    // The next machine stops on its way, or the next suspend.
    public func failNextCreation() {
        mac.api.failNext(.create, with: ProblemError(502, .imageUnavailable, "The download stopped."))
    }

    public func failNextSuspend() {
        mac.api.failNext(.suspend, with: ProblemError(409, .cannotSuspend, "The Mac’s disk is full."))
    }
}
