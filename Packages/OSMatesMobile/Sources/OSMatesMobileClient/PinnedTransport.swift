import Foundation
import HTTPTypes
import OSMatesMobileDomain
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import OpenAPIRuntime
import OpenAPIURLSession

struct PinnedTransport: ClientTransport {
    var session: PinnedSession

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        try await session.use { session in
            try await URLSessionTransport(configuration: .init(session: session))
                .send(request, body: body, baseURL: baseURL, operationID: operationID)
        }
    }
}

extension Client {
    // The one list of middlewares, for a Mac and for the demo.
    public init(
        serverURL: URL, transport: any ClientTransport, agent: UserAgent, confirmation: ConfirmationMiddleware? = nil
    ) {
        // A signature's nonce works once, so a repeat goes around the confirmation and starts without one.
        var middlewares: [any ClientMiddleware] = [HeaderFieldMiddleware(), ProblemMiddleware(), RepeatMiddleware()]
        if let confirmation { middlewares.append(confirmation) }
        self.init(
            serverURL: serverURL, transport: transport, middlewares: middlewares + [UserAgentMiddleware(agent: agent)])
    }

    init(
        _ session: PinnedSession, at address: MacAddress, agent: UserAgent, confirmation: ConfirmationMiddleware?
    ) throws(MacFailure) {
        guard let url = URL(string: "https://\(address.text)") else { throw .unreachable }
        self.init(
            serverURL: url, transport: PinnedTransport(session: session), agent: agent, confirmation: confirmation)
    }
}
