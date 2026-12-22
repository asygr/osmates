import Foundation
import HTTPTypes
import OpenAPIRuntime

// The generated code percent-encodes a header field's value and decodes one it reads, which makes `"abc"` into
// `%22abc%22`: no ETag, Range or Content-Disposition a browser or a proxy knows. This keeps the fields on the wire as
// their RFCs have them.
//
// In a client it goes first, so that what is signed after it is what is sent. In a server it goes last, next to the
// generated code.
public struct HeaderFieldMiddleware: ClientMiddleware, ServerMiddleware {
    // The generated code reads these as they are.
    private static let plain: Set<HTTPField.Name> = [.accept, .contentType]
    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    public init() {}

    public func intercept(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String,
        next: @Sendable (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)
    ) async throws -> (HTTPResponse, HTTPBody?) {
        var request = request
        request.headerFields = Self.written(request.headerFields)
        var (response, answer) = try await next(request, body, baseURL)
        response.headerFields = Self.readable(response.headerFields)
        return (response, answer)
    }

    public func intercept(
        _ request: HTTPRequest, body: HTTPBody?, metadata: ServerRequestMetadata, operationID: String,
        next: @Sendable (HTTPRequest, HTTPBody?, ServerRequestMetadata) async throws -> (HTTPResponse, HTTPBody?)
    ) async throws -> (HTTPResponse, HTTPBody?) {
        var request = request
        request.headerFields = Self.readable(request.headerFields)
        var (response, answer) = try await next(request, body, metadata)
        response.headerFields = Self.written(response.headerFields)
        return (response, answer)
    }

    // What the generated code wrote, for the wire.
    private static func written(_ fields: HTTPFields) -> HTTPFields {
        changed(fields) { $0.removingPercentEncoding }
    }

    // What came over the wire, for the generated code to read.
    private static func readable(_ fields: HTTPFields) -> HTTPFields {
        changed(fields) { $0.addingPercentEncoding(withAllowedCharacters: unreserved) }
    }

    private static func changed(_ fields: HTTPFields, _ change: (String) -> String?) -> HTTPFields {
        var changed = HTTPFields()
        for field in fields {
            guard !plain.contains(field.name), let value = change(field.value) else {
                changed.append(field)
                continue
            }
            changed.append(HTTPField(name: field.name, value: value))
        }
        return changed
    }
}
