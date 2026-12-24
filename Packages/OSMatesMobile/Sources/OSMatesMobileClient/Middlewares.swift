import Foundation
import HTTPTypes
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import OpenAPIRuntime

// As in OSMates/1.2 (iPhone18,1; iOS 27.3).
public struct UserAgent: Sendable {
    public var text: String

    public init(appVersion: String, model: String, system: String) {
        text = "OSMates/\(appVersion) (\(model); \(system))"
    }
}

struct UserAgentMiddleware: ClientMiddleware {
    var agent: UserAgent

    func intercept(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String,
        next: @Sendable (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)
    ) async throws -> (HTTPResponse, HTTPBody?) {
        var request = request
        request.headerFields[.userAgent] = agent.text
        return try await next(request, body, baseURL)
    }
}

// A dropped connection isn't an answer, so a request that may arrive twice is sent once more.
struct RepeatMiddleware: ClientMiddleware {
    func intercept(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String,
        next: @Sendable (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)
    ) async throws -> (HTTPResponse, HTTPBody?) {
        do {
            return try await next(request, body, baseURL)
        } catch let error as URLError
            where error.code == .networkConnectionLost && Self.canRepeat(request, body, operationID)
        {
            return try await next(request, body, baseURL)
        }
    }

    // A stream has its own way to go on, with the last event it saw.
    private static func canRepeat(_ request: HTTPRequest, _ body: HTTPBody?, _ operationID: String) -> Bool {
        guard operationID != Operations.StreamEvents.id, body.map({ $0.iterationBehavior == .multiple }) != false else {
            return false
        }
        return request.method == .get || request.method == .put || request.method == .delete
            || OperationRule.all[operationID]?.isRepeatSafe == true
            || request.headerFields[.idempotencyKey] != nil
    }
}
