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

// Whether this Mac has its own recovery key, nil while its keychain doesn't answer, the offer of one the app shows next,
// a store's recovery recipient that waits for the person, and the store whose recovery key covers this Mac's machines
// that don't roam while it has none of its own.
public struct RecoveryKeyStatus: Codable, Hashable, Sendable {
    public var made: Bool?
    public var offer: RecoveryKeyOffer?
    public var storeOffer: StoreRecoveryOffer?
    public var storeKey: String?

    public init(
        made: Bool?, offer: RecoveryKeyOffer? = nil, storeOffer: StoreRecoveryOffer? = nil, storeKey: String? = nil
    ) {
        self.made = made
        self.offer = offer
        self.storeOffer = storeOffer
        self.storeKey = storeKey
    }
}

// A store's recovery recipient that a Mac with no recovery key of its own puts in its machines that don't roam
// (ADR-0260 point 15).
public struct StoreRecoveryRecipient: Codable, Hashable, Sendable {
    public var store: String
    public var recipient: RecoveryRecipient

    public init(store: String, recipient: RecoveryRecipient) {
        self.store = store
        self.recipient = recipient
    }
}

// The store's roster that names a recovery recipient another Mac chose, which this Mac's machines that don't roam take
// only once the person says so. One the person put off isn't offered again until a roster names another key.
public struct StoreRecoveryOffer: Codable, Hashable, Sendable {
    public var store: String
    public var roster: UInt64
    public var isDismissed: Bool

    public init(store: String, roster: UInt64, isDismissed: Bool = false) {
        self.store = store
        self.roster = roster
        self.isDismissed = isDismissed
    }
}
