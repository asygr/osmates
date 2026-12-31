// Where an Android machine says it is; absent is off (ADR-0296).
public enum MachineLocation: Codable, Hashable, Sendable {
    case place(latitude: Double, longitude: Double)

    public func validate() throws {
        switch self {
        case .place(let latitude, let longitude):
            guard (-90...90).contains(latitude), (-180...180).contains(longitude) else {
                throw LocationError.invalidPlace
            }
        }
    }
}

extension MachineLocation: EncodedCases {
    public enum EncodedCase: String, CaseIterable, Hashable, Sendable {
        case place
    }

    public var encodedCase: EncodedCase {
        switch self {
        case .place: .place
        }
    }
}

public enum LocationError: Error, Codable, Hashable, Sendable, Worded {
    case notOnThisMachine
    case invalidPlace

    public func description(in words: Wording) -> String {
        switch self {
        case .notOnThisMachine:
            words("Only Android machines have a location.")
        case .invalidPlace:
            words("A latitude is -90 to 90 degrees, and a longitude -180 to 180.")
        }
    }
}
