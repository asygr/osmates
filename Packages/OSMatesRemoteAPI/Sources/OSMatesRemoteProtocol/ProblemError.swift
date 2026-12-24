import Foundation
import HTTPTypes
import OSMatesRemoteAPI
import OpenAPIRuntime

// A refusal on its way to the client, as RFC 9457 has it.
public struct ProblemError: Error {
    public typealias Code = Components.Schemas.ProblemCode.Value1Payload

    public var status: Int
    public var code: Code
    public var title: String
    // What to do about it.
    public var detail: String?
    public var kind: Components.Schemas.Problem.KindPayload?
    public var machineID: String?
    public var jobID: String?
    public var fields: [(HTTPField.Name, String)]
    public var confirmation: Components.Schemas.Problem.ConfirmationPayload?
    // With `questionClosed`.
    public var closing: Components.Schemas.Closing?
    // With `hostKeyChanged`, the machine's new ones.
    public var fingerprints: [String] = []
    // What in the body is wrong, all of it at once.
    public var errors: [Components.Schemas.FieldError]

    public init(
        _ status: Int, _ code: Code, _ title: String, fields: [(HTTPField.Name, String)] = [],
        errors: [Components.Schemas.FieldError] = []
    ) {
        self.status = status
        self.code = code
        self.title = title
        self.fields = fields
        self.errors = errors
    }

    // The runtime's own ErrorHandlingMiddleware answers without a body, which this contract doesn't allow.
    public init(answering error: any Error) {
        switch error {
        case let problem as ProblemError: self = problem
        case let error as ServerError: self.init(answering: error.underlyingError)
        case let missing as Unimplemented:
            self.init(404, .noSuchOperation, "\(missing.operation) isn't there yet.")
        case let known as any HTTPResponseConvertible where known.httpStatus.code < 500:
            self.init(400, .invalidRequest, "The request can't be read.")
        default: self.init(500, .internalError, "Something went wrong on this Mac.")
        }
    }

    public var problem: Components.Schemas.Problem {
        .init(
            _type: "tag:osmates.com,2026:problem/\(code.rawValue)", title: title, status: status, detail: detail,
            code: .init(code),
            kind: kind, errors: errors.isEmpty ? nil : errors, machineId: machineID, jobId: jobID,
            closing: closing, fingerprints: fingerprints.isEmpty ? nil : fingerprints, confirmation: confirmation)
    }

    public func response() throws -> (HTTPResponse, HTTPBody?) {
        var response = HTTPResponse(status: .init(code: status))
        response.headerFields[.contentType] = "application/problem+json"
        if status == 401 { response.headerFields[.wwwAuthenticate] = "OSMates error=\"\(code.rawValue)\"" }
        for (name, value) in fields { response.headerFields[name] = value }
        return (response, HTTPBody(try TokenJSON.encode(problem)))
    }
}
