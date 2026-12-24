import Foundation

// A reason in what osmatesd publishes or saves. The API's JSON has its English alone, and a cause this build doesn't
// know reads as none, never as an unreadable machine (ADR-0275).
@propertyWrapper
public struct StatedReason: Codable, Hashable, Sendable {
    public var wrappedValue: FailureReason?

    public init(wrappedValue: FailureReason?) {
        self.wrappedValue = wrappedValue
    }

    public init(from decoder: any Decoder) throws {
        if let english = try? decoder.singleValueContainer().decode(String.self) {
            wrappedValue = FailureReason(english)
        } else {
            wrappedValue = try? FailureReason(from: decoder)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        if PublishedJSON.writes(encoder) {
            try wrappedValue?.text.encode(to: encoder)
        } else {
            try wrappedValue?.encode(to: encoder)
        }
    }
}

// The synthesized Codable asks for these; without a reason the key is absent, as an optional's is.
extension KeyedDecodingContainer {
    public func decode(_ type: StatedReason.Type, forKey key: Key) throws -> StatedReason {
        try decodeIfPresent(type, forKey: key) ?? StatedReason(wrappedValue: nil)
    }
}

extension KeyedEncodingContainer {
    public mutating func encode(_ value: StatedReason, forKey key: Key) throws {
        try encodeIfPresent(value.wrappedValue == nil ? nil : value, forKey: key)
    }
}
