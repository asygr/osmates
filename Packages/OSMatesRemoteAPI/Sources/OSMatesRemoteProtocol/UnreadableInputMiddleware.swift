import HTTPTypes
import OpenAPIRuntime

// The runtime throws some of what it can't read, such as a query's name without a value, as errors that say nothing of
// the request, and a server would answer 500. A server has this one last: an error without an input is then the
// client's.
public struct UnreadableInputMiddleware: ServerMiddleware {
    public init() {}

    public func intercept(
        _ request: HTTPRequest, body: HTTPBody?, metadata: ServerRequestMetadata, operationID: String,
        next: @Sendable (HTTPRequest, HTTPBody?, ServerRequestMetadata) async throws -> (HTTPResponse, HTTPBody?)
    ) async throws -> (HTTPResponse, HTTPBody?) {
        do {
            return try await next(request, body, metadata)
        } catch let error as ServerError where error.operationInput == nil {
            throw ProblemError(400, .invalidRequest, "The request can't be read.")
        }
    }
}
