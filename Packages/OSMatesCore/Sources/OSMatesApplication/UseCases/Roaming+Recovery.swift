import Foundation
import OSMatesDomain

// A Mac with no recovery key of its own takes a store's for its machines that don't roam (ADR-0260 point 15). One the
// person gave this Mac, to make the store, to join it or as its new key, it takes at once. One another Mac chose
// waits in osmatesd's status until `recovery-key use --store` takes it: the person decides whether that Mac's choice
// opens this Mac's machines.
extension Roaming {
    // The key of `shown`, the roster whose key the person saw, only while the newest roster still names it.
    func useRecoveryKey(_ name: String, shown: UInt64?) async throws -> RoamingRosterChange {
        try await editions.require(.machineRoaming, .keep)
        var session = try await open(name)
        try await refreshForChange(&session)
        _ = try session.member()
        guard try deviceKeys.recoveryRecipient() == nil else {
            throw ServiceError.invalidInput(
                "This Mac has a recovery key of its own, which covers its machines that don't roam.")
        }
        let chain = try session.chain()
        let newest = chain.newest
        if let shown, chain.roster(shown)?.recovery != newest.recovery {
            throw ServiceError.invalidInput(
                "\(name)'s roster \(newest.number) names another recovery key than roster \(shown) did.")
        }
        let resealing = try await useRecovery(StoreRecoveryRecipient(store: name, recipient: newest.recovery))
        return RoamingRosterChange(store: name, roster: newest.number, resealing: resealing)
    }

    // The offer the person put off, while it is still the one osmatesd shows.
    func dismissRecoveryOffer(_ name: String, roster: UInt64) throws -> RoamingReply {
        guard let settings, var kept = settings.storeRecoveryOffer, kept.offer.store == name,
            kept.offer.roster == roster
        else { return .done }
        kept.isDismissed = true
        settings.setStoreRecoveryOffer(kept)
        return .done
    }

    // After a roster this Mac verified or signed. Only the store whose key this Mac uses, or any while it uses none,
    // and one offer at a time. One the person put off stays off until a roster names another key.
    func followRecovery(_ state: RoamingStoreState, me: String, chosenHere: Bool) async {
        guard bundles != nil, let settings, let chain = try? chains.chain(of: state.rosters, store: state.name),
            chain.newest.mac(me) != nil
        else { return }
        let newest = chain.newest
        let used: StoreRecoveryRecipient?
        do {
            guard try deviceKeys.recoveryRecipient() == nil else { return }
            used = try deviceKeys.storeRecoveryRecipient()
        } catch {
            return
        }
        let name = state.name
        if let used, used.store != name { return }
        if used?.recipient.kid == newest.recovery.kid {
            if settings.storeRecoveryOffer?.offer.store == name {
                settings.setStoreRecoveryOffer(nil)
            }
            return
        }
        guard chosenHere else {
            let offered = settings.storeRecoveryOffer
            if offered.map({ $0.offer.store == name }) ?? true,
                offered.map({ !$0.isDismissed || chain.roster($0.offer.roster)?.recovery != newest.recovery }) ?? true
            {
                let offer = StoreRecoveryOffer(store: name, roster: newest.number)
                settings.setStoreRecoveryOffer(KeptStoreRecoveryOffer(offer))
            }
            return
        }
        do {
            _ = try await useRecovery(StoreRecoveryRecipient(store: name, recipient: newest.recovery))
        } catch {
            log("\(name)'s recovery key covers none of this Mac's machines that don't roam yet: \(error)")
        }
    }

    // In the keychain before any key protector, as this Mac's own.
    private func useRecovery(_ used: StoreRecoveryRecipient) async throws -> RecoveryKeyResealing {
        let library = try library
        try deviceKeys.setStoreRecoveryRecipient(used)
        if settings?.storeRecoveryOffer?.offer.store == used.store {
            settings?.setStoreRecoveryOffer(nil)
        }
        return try await library.resealToStoreRecovery(used)
    }
}
