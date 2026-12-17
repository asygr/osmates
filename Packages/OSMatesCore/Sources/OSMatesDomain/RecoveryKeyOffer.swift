import Foundation

// When the app offers this Mac's own recovery key, once each, until the person makes one or skips it (ADR-0260 point
// 15). Settings > General offers it at any time.
public enum RecoveryKeyOffer: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    case firstWindowsMachine
    case firstSealing

    public var id: Self { self }
}

// What a new recovery recipient reached: the key protectors this Mac sealed again with it, and the machines whose key
// protector it couldn't open or write, which keep the recipients they had.
public struct RecoveryKeyResealing: Codable, Hashable, Sendable {
    public var resealed: Int
    public var notResealed: [String]

    public init(resealed: Int, notResealed: [String]) {
        self.resealed = resealed
        self.notResealed = notResealed
    }
}

// Whether this Mac has its own recovery key, nil while its keychain doesn't answer, and the offer of one the app shows
// next.
public struct RecoveryKeyStatus: Codable, Hashable, Sendable {
    public var made: Bool?
    public var offer: RecoveryKeyOffer?

    public init(made: Bool?, offer: RecoveryKeyOffer? = nil) {
        self.made = made
        self.offer = offer
    }
}
