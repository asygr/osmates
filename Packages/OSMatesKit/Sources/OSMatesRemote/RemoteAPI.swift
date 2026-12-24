import Foundation
import HTTPTypes
import Hummingbird
import Logging
import NIOCore
import OSMatesApplication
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

    init(service: any DeviceCallService, rates: RemoteRequestRates = RemoteRequestRates()) throws {
        try self.init(service: service, operations: RemoteOperations(service: service), rates: rates)
    }

    init(
        service: any DeviceCallService, operations: some APIProtocol,
        rules: [String: OperationRule] = OperationRule.all, rates: RemoteRequestRates = RemoteRequestRates(),
        agents: (any DeviceMCPEndpoint)? = nil
    ) throws {
        let router = Router()
        router.add(middleware: RemoteRequestMiddleware(rates: rates))
        let middlewares: [any ServerMiddleware] = [
            RemoteCallMiddleware(rules: rules, service: service, rates: rates), HeaderFieldMiddleware(),
            UnreadableInputMiddleware(),
        ]
        try operations.registerHandlers(on: router, serverURL: Servers.Server1.url(), middlewares: middlewares)
        if let agents { RemoteAgents(endpoint: agents, service: service).register(on: router) }
        responder = router.buildResponder()
    }

    // `caller` is asked again by an operation that waits for its caller to be paired.
    func respond(
        to request: Request, from caller: @escaping @Sendable () -> RemoteCaller?, on channel: any Channel
    ) async throws -> Response {
        let response = try await RemoteCaller.$current.withValue(caller()) {
            try await RemoteCaller.$latest.withValue(caller) {
                try await Self.$channel.withValue(channel) {
                    try await responder.respond(
                        to: request,
                        context: BasicRequestContext(
                            source: ApplicationRequestContextSource(channel: channel, logger: Self.silent)))
                }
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
            guard rates.admit(RemoteCaller.current?.id) else {
                throw ProblemError(
                    429, .tooManyRequests, "These are more requests than the Mac takes.", fields: [(.retryAfter, "1")])
            }
            var response = try await next(request, context)
            response.headers[.date] = Date.now.formatted(.http)
            return response
        } catch {
            let problem = Self.problem(of: error)
            if RemoteCaller.current?.id == nil { RemoteCaller.reports?.refusedStranger() }
            if problem.status >= 500 {
                Self.logger.error("A request failed: \(String(describing: error), privacy: .private)")
            }
            // Rather than read a body to its end that was too large to begin with, or that stopped.
            let (head, body) = try RemoteAnswer.encoded(
                problem, isLast: problem.code == .tooLarge || problem.code == .uploadStopped)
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
