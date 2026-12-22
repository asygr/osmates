import Foundation
import OSMatesRemoteAPI
import OpenAPIRuntime

// The longest body an operation takes, which the document can't say.
public enum BodyLimit {
    public static let text = 16 << 20
    public static let json = 64 * 1024
    public static let pairing = 16 * 1024

    private static let pairings: Set = [Operations.StartPairing.id, Operations.RevealPairingNonce.id]

    private static let uploads: Set = [Operations.UploadFile.id]

    // Nil for an upload's file, whose body is a stream.
    public static func longest(of contentType: String?, for operationID: String) -> Int? {
        switch (contentType ?? "").prefix(while: { $0 != ";" }).lowercased() {
        case "application/octet-stream" where uploads.contains(operationID): nil
        case "text/plain": text
        default: pairings.contains(operationID) ? pairing : json
        }
    }

    public static func collect(_ body: HTTPBody, upTo limit: Int) async throws -> Data {
        let tooLarge = ProblemError(413, .tooLarge, "This is more than the Mac takes at once.")
        if case .known(let length) = body.length, length > limit { throw tooLarge }
        var data = Data()
        do {
            for try await chunk in body {
                guard data.count + chunk.count <= limit else { throw tooLarge }
                data += chunk
            }
        } catch let error as ProblemError {
            throw error
        } catch {
            throw ProblemError(400, .invalidRequest, "The request's body broke off.")
        }
        return data
    }
}
