import Foundation
import HTTPTypes
import OSMatesRemoteAPI
import OpenAPIRuntime

// Answers any `confirmationRequired`, whatever the operation, so a Mac may ask for one where an older app expects none.
public struct ConfirmationMiddleware: ClientMiddleware {
    // The longest text a clipboard takes. An upload is a stream that can't be sent twice, and is never asked about.
    public static let longestBody = 16 << 20

    var macID: String
    var keyID: String
    var sign: @Sendable (Data) async throws -> Data

    public init(macID: String, keyID: String, sign: @escaping @Sendable (Data) async throws -> Data) {
        self.macID = macID
        self.keyID = keyID
        self.sign = sign
    }

    public func intercept(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String,
        next: @Sendable (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)
    ) async throws -> (HTTPResponse, HTTPBody?) {
        let (response, answer) = try await next(request, body, baseURL)
        guard response.status == .unauthorized, let challenge = response.headerFields[.acceptSignature],
            body.map({ $0.iterationBehavior == .multiple }) ?? true
        else { return (response, answer) }
        var sent: Data?
        if let body { sent = try await Data(collecting: body, upTo: Self.longestBody) }
        var signed = request
        try await ConfirmationSignature.sign(
            &signed, body: sent, answering: challenge, macID: macID, keyID: keyID, at: .now, sign: sign)
        return try await next(signed, sent.map { HTTPBody($0) }, baseURL)
    }
}
