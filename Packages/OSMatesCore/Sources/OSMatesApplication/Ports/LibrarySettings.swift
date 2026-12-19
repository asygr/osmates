import Foundation
import OSMatesDomain

// The library's settings that osmatesd keeps (ADR-0124).
public protocol LibrarySettings: Sendable {
    // Off until the person turns it on: machine bundles stay out of Time Machine.
    var backsUpMachines: Bool { get }
    func setBacksUpMachines(_ on: Bool)
    // The offer of the recovery key the app shows next, which each occasion makes once (ADR-0260 point 15).
    var recoveryKeyOffer: RecoveryKeyOffer? { get }
    var madeRecoveryKeyOffers: Set<RecoveryKeyOffer> { get }
    func setRecoveryKeyOffer(_ offer: RecoveryKeyOffer?, made: Set<RecoveryKeyOffer>)
    var storeRecoveryOffer: KeptStoreRecoveryOffer? { get }
    func setStoreRecoveryOffer(_ offer: KeptStoreRecoveryOffer?)
}

// A store's recovery key offer as osmatesd keeps it, with whether the person put it off, which only osmatesd reads
// (ADR-0260 point 15).
public struct KeptStoreRecoveryOffer: Codable, Hashable, Sendable {
    public var offer: StoreRecoveryOffer
    public var isDismissed: Bool

    public init(_ offer: StoreRecoveryOffer, isDismissed: Bool = false) {
        self.offer = offer
        self.isDismissed = isDismissed
    }
}
