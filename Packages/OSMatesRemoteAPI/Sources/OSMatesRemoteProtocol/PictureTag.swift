import CryptoKit
import Foundation

// The ETag of bytes that change without a version (RFC 9110 section 8.8.3).
public struct PictureTag: Hashable, Sendable {
    public let text: String

    public init(_ data: Data) {
        text = "\"\(Data(SHA256.hash(data: data).prefix(12)).base64URL)\""
    }

    // Against an If-None-Match, which may name several and compares weakly.
    public func matches(_ field: String?) -> Bool {
        (field ?? "").split(separator: ",").contains { part in
            let tag = part.trimmingCharacters(in: .whitespaces)
            return tag == "*" || (tag.hasPrefix("W/") ? String(tag.dropFirst(2)) : tag) == text
        }
    }
}
