import Foundation
import OSMatesDomain

// A fixed location's fields, in degrees, with a decimal point or a comma.
public struct PlaceDraft: Hashable, Sendable {
    public var latitude = ""
    public var longitude = ""

    public init(_ location: MachineLocation?) {
        guard case .place(let latitude, let longitude) = location else { return }
        self.latitude = Self.text(latitude)
        self.longitude = Self.text(longitude)
    }

    // Nil until both are degrees on the globe.
    public var location: MachineLocation? {
        guard let latitude = Self.degrees(latitude), let longitude = Self.degrees(longitude) else { return nil }
        let place = MachineLocation.place(latitude: latitude, longitude: longitude)
        return (try? place.validate()) == nil ? nil : place
    }

    public static func text(_ degrees: Double) -> String {
        degrees.formatted(
            .number.precision(.fractionLength(0...6)).grouping(.never).locale(Locale(identifier: "en_US_POSIX")))
    }

    private static func degrees(_ text: String) -> Double? {
        Double(text.trimmingCharacters(in: .whitespaces).replacing(",", with: "."))
    }
}
