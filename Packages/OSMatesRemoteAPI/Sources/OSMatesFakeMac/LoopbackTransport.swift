import Foundation
import HTTPTypes
import OSMatesRemoteProtocol
import OpenAPIRuntime
import Synchronization

// Hands the generated client's requests to the generated server's handlers, in one process.
public final class LoopbackTransport: ServerTransport, ClientTransport {
    public typealias Handler =
        @Sendable (HTTPRequest, HTTPBody?, ServerRequestMetadata) async throws -> (HTTPResponse, HTTPBody?)

    private struct Route: Sendable {
        var method: HTTPRequest.Method
        var parts: [Substring]
        var handler: Handler
        var parameterCount: Int { parts.count { $0.hasPrefix("{") } }

        // Nil for another path.
        func parameters(of path: [Substring]) -> [String: Substring]? {
            guard path.count == parts.count else { return nil }
            var parameters: [String: Substring] = [:]
            for (expected, found) in zip(parts, path) {
                if expected.hasPrefix("{") {
                    parameters[String(expected.dropFirst().dropLast())] = found
                } else if expected != found {
                    return nil
                }
            }
            return parameters
        }
    }

    private let routes = Mutex<[Route]>([])
    private let caller: Mutex<Caller?>
    private let received = Mutex<[HTTPRequest]>([])

    init(caller: Caller?) { self.caller = Mutex(caller) }

    // Every request as it arrived, to test what a client sent.
    public var requests: [HTTPRequest] { received.withLock { $0 } }

    public func connect(as caller: Caller?) { self.caller.withLock { $0 = caller } }

    // A path without a parameter goes before one that has a parameter in the same place, as OpenAPI has it.
    public func register(_ handler: @escaping Handler, method: HTTPRequest.Method, path: String) throws {
        let route = Route(method: method, parts: path.split(separator: "/"), handler: handler)
        routes.withLock { routes in
            let index = routes.firstIndex { $0.parameterCount > route.parameterCount } ?? routes.endIndex
            routes.insert(route, at: index)
        }
    }

    public func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        received.withLock { $0.append(request) }
        let path = (request.path ?? "/").prefix { $0 != "?" }.split(separator: "/")
        for route in routes.withLock({ $0 }) where route.method == request.method {
            guard let parameters = route.parameters(of: path) else { continue }
            return try await Caller.$current.withValue(caller.withLock { $0 }) {
                try await route.handler(request, body, ServerRequestMetadata(pathParameters: parameters))
            }
        }
        return try ProblemError(404, .noSuchOperation, "This Mac has nothing here.").response()
    }
}
