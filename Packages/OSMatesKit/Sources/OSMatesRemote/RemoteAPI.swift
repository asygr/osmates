import Foundation
import HTTPTypes
import Hummingbird
import Logging
import NIOCore
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import OpenAPIHummingbird
import OpenAPIRuntime
import os

// The remote API's requests, from a parsed head to an answer. Every operation passes `middlewares` in order.
struct RemoteAPI: Sendable {
    // Nothing of a request goes into a log.
    static let silent = Logging.Logger(label: "remote-api") { _ in SwiftLogNoOpLogHandler() }

    // The connection a request came on.
    @TaskLocal static var channel: (any Channel)?

    private let responder: RouterResponder<BasicRequestContext>

    init(
        operations: some APIProtocol = RemoteOperations(), rules: [String: OperationRule] = OperationRule.all,
        rates: RemoteRequestRates = RemoteRequestRates()
    ) throws {
        let router = Router()
        router.add(middleware: RemoteRequestMiddleware(rates: rates))
        let middlewares: [any ServerMiddleware] = [
            RemoteCallerMiddleware(rules: rules), HeaderFieldMiddleware(), UnreadableInputMiddleware(),
        ]
        try operations.registerHandlers(on: router, serverURL: Servers.Server1.url(), middlewares: middlewares)
        responder = router.buildResponder()
    }

    func respond(to request: Request, from caller: RemoteCaller?, on channel: any Channel) async throws -> Response {
        let response = try await RemoteCaller.$current.withValue(caller) {
            try await Self.$channel.withValue(channel) {
                try await responder.respond(
                    to: request,
                    context: BasicRequestContext(
                        source: ApplicationRequestContextSource(channel: channel, logger: Self.silent)))
            }
        }
        return request.method == .head ? response.createHeadResponse() : response
    }
}

// Around the routes, so a request to none of them counts and gets a problem too.
struct RemoteRequestMiddleware: RouterMiddleware {
    typealias Context = BasicRequestContext

    private static let logger = os.Logger(subsystem: "com.osmates.OSMates", category: "remote")

    let rates: RemoteRequestRates

    func handle(
        _ request: Request, context: Context, next: (Request, Context) async throws -> Response
    ) async throws -> Response {
        do {
            guard rates.admit(RemoteCaller.current?.device) else {
                throw ProblemError(
                    429, .tooManyRequests, "These are more requests than the Mac takes.", fields: [(.retryAfter, "1")])
            }
            var response = try await next(request, context)
            response.headers[.date] = Date.now.formatted(.http)
            return response
        } catch {
            let problem = Self.problem(of: error)
            if problem.status >= 500 {
                Self.logger.error("A request failed: \(String(describing: error), privacy: .private)")
            }
            // Rather than read a body to its end that was too large to begin with.
            let (head, body) = try RemoteAnswer.encoded(problem, isLast: problem.status == 413)
            return Response(status: head.status, headers: head.headerFields, body: ResponseBody(byteBuffer: body))
        }
    }

    private static func problem(of error: any Error) -> ProblemError {
        if let error = error as? HTTPError, error.status == .notFound {
            return ProblemError(404, .noSuchOperation, "This Mac doesn't know the request.")
        }
        return ProblemError(answering: error)
    }
}

// Who may call an operation, and how much it reads (docs/remote-protocol.md sections 3 and 11).
struct RemoteCallerMiddleware: ServerMiddleware {
    let rules: [String: OperationRule]

    func intercept(
        _ request: HTTPTypes.HTTPRequest, body: HTTPBody?, metadata: ServerRequestMetadata, operationID: String,
        next:
            @Sendable (HTTPTypes.HTTPRequest, HTTPBody?, ServerRequestMetadata) async throws -> (
                HTTPTypes.HTTPResponse, HTTPBody?
            )
    ) async throws -> (HTTPTypes.HTTPResponse, HTTPBody?) {
        guard let rule = rules[operationID] else {
            throw ProblemError(500, .internalError, "\(operationID) has no rule.")
        }
        let caller = RemoteCaller.current?.kind ?? .anyone
        guard rule.allows(caller) else {
            throw caller == .anyone
                ? ProblemError(401, .deviceNotPaired, "This Mac isn't paired with the device.")
                : ProblemError(404, .callerNotAllowed, "This device can't do that.")
        }
        guard let body else { return try await next(request, nil, metadata) }
        guard let limit = BodyLimit.longest(of: request.headerFields[.contentType], for: operationID) else {
            RemoteAPI.channel?.triggerUserOutboundEvent(RemoteConnectionHandler.BodyIsStream(), promise: nil)
            return try await next(request, body, metadata)
        }
        return try await next(request, HTTPBody(try await BodyLimit.collect(body, upTo: limit)), metadata)
    }
}
