import Foundation
import HTTPTypes
import OSMatesRemoteAPI
import OpenAPIRuntime

// Turns any refusal into RemoteFailure, so `.ok` can be used. It goes first in the client's list, outside
// ConfirmationMiddleware, which has to see the 401 before.
public struct ProblemMiddleware: ClientMiddleware {
    static let longestProblem = 256 * 1024

    public init() {}

    public func intercept(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String,
        next: @Sendable (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)
    ) async throws -> (HTTPResponse, HTTPBody?) {
        let (response, answer) = try await next(request, body, baseURL)
        let type = response.headerFields[.contentType]?.lowercased()
        guard type?.hasPrefix("application/problem+json") == true, let answer else { return (response, answer) }
        let data = try await Data(collecting: answer, upTo: Self.longestProblem)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        throw RemoteFailure.refused(
            try decoder.decode(Components.Schemas.Problem.self, from: data),
            retryAfter: response.headerFields[.retryAfter].flatMap { Int($0) })
    }
}
