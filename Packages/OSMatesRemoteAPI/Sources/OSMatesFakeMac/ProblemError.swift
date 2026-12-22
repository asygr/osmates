import Foundation
import HTTPTypes
import OSMatesRemoteAPI
import OpenAPIRuntime

struct ProblemError: Error {
    typealias Code = Components.Schemas.ProblemCode.Value1Payload

    var status: Int
    var code: Code
    var title: String
    var fields: [(HTTPField.Name, String)] = []
    var confirmation: Components.Schemas.Problem.ConfirmationPayload?

    init(_ status: Int, _ code: Code, _ title: String, fields: [(HTTPField.Name, String)] = []) {
        self.status = status
        self.code = code
        self.title = title
        self.fields = fields
    }

    var problem: Components.Schemas.Problem {
        .init(
            _type: "tag:osmates.com,2026:problem/\(code.rawValue)", title: title, status: status, code: .init(code),
            confirmation: confirmation)
    }

    func response() throws -> (HTTPResponse, HTTPBody?) {
        var response = HTTPResponse(status: .init(code: status))
        response.headerFields[.contentType] = "application/problem+json"
        if status == 401 { response.headerFields[.wwwAuthenticate] = "OSMates error=\"\(code.rawValue)\"" }
        for (name, value) in fields { response.headerFields[name] = value }
        return (response, HTTPBody(try JSONEncoder().encode(problem)))
    }
}

struct Unimplemented: Error { var operation: String }
