import Foundation
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import OpenAPIRuntime

// A Mac in one process that follows the document's rules and holds only what a test or the app's demo needs.
public struct FakeMac: Sendable {
    // The thumbprint of the Mac's signing key.
    public let id: String
    public let transport: LoopbackTransport
    public let api: FakeAPI
    private let serverURL: URL

    public init(
        caller: Caller?, contents: FakeContents = .init(), rules: [String: OperationRule] = OperationRule.all,
        now: @escaping @Sendable () -> Date = { .now }
    ) throws {
        let passkeys = Confirmations(limit: 64, isLimitPerCaller: false, now: now)
        serverURL = try Servers.Server1.url()
        transport = LoopbackTransport(caller: caller)
        api = FakeAPI(contents: contents, passkeys: passkeys, now: now)
        id = api.desk.signingKey.publicKey.thumbprint
        try api.registerHandlers(
            on: transport, serverURL: serverURL,
            middlewares: [
                ContractMiddleware(macID: id, passkeys: passkeys, rules: rules, now: now), HeaderFieldMiddleware(),
                UnreadableInputMiddleware(),
            ])
    }

    public func client(_ middlewares: [any ClientMiddleware] = []) -> Client {
        Client(serverURL: serverURL, transport: transport, middlewares: [HeaderFieldMiddleware()] + middlewares)
    }
}
