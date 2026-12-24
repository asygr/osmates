import Foundation
import HTTPTypes
import OSMatesRemoteAPI
import OpenAPIRuntime

// What a call can end with, for the screens.
public enum RemoteFailure: Error, Sendable {
    // The Mac said no, with its words.
    case refused(Components.Schemas.Problem, retryAfter: Int?)
    // No answer, or one that can't be read. `URLError` and the errors of this module arrive here as they were thrown.
    case failed(operation: String?, any Error)

    // Every call goes through here. The runtime's ClientError prints the whole input, a new machine's password
    // included, so it is taken apart before anything can log it.
    public static func catching<Output>(
        _ call: () async throws -> Output
    ) async throws(RemoteFailure) -> Output {
        do {
            return try await call()
        } catch let failure as RemoteFailure {
            throw failure
        } catch let error as ClientError {
            if let failure = error.underlyingError as? RemoteFailure { throw failure }
            throw .failed(operation: error.operationID, error.underlyingError)
        } catch {
            throw .failed(operation: nil, error)
        }
    }

    public var problem: Components.Schemas.Problem? {
        if case .refused(let problem, _) = self { problem } else { nil }
    }
}
