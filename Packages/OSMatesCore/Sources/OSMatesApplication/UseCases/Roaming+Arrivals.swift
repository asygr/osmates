import Foundation
import OSMatesDomain

extension Roaming {
    // Whether `sender`, a Mac of the store by its device ID there, may have this one take the machine: by the pointer
    // in the store, which the Mac that parked it signed. Once the machine is here or on its way, the store no longer
    // says who parked it, so this Mac keeps whose order it was, and only that one may ask again.
    public func takesArrival(of roamingID: String, in storeID: String, from sender: String) async throws -> Bool {
        guard RoamingIDs.isID(roamingID), let state = try stores().first(where: { $0.store == storeID }) else {
            throw ServiceError.roaming(.unknownStore(storeID))
        }
        let bundle = await bundles?.machine(roamingID: roamingID)
        var context = try await context(state.name, roamingID: roamingID, name: bundle?.name ?? roamingID)
        switch context.standing(of: bundle) {
        case .here, .arriving: return context.record.sentBy == sender
        case .enabling, .parking, .parked, .fork: break
        }
        guard case .accepted(let pointer, let signed, _) = try await readPointer(&context, settling: false),
            pointer.mac == nil,
            try context.session.chain().newest.macs.first(where: { $0.signerKID == signed.signerKID })?.device == sender
        else { return false }
        try note(sender: sender, of: roamingID, in: state.name)
        return true
    }

    // Read and written in one step, as another request about the machine may have changed its record meanwhile.
    private func note(sender: String, of roamingID: String, in store: String) throws {
        var recorded = try stores()
        guard let index = recorded.firstIndex(where: { $0.name == store }),
            let machine = recorded[index].machines.firstIndex(where: { $0.roamingID == roamingID })
        else { throw ServiceError.roaming(.unknownStore(store)) }
        recorded[index].machines[machine].sentBy = sender
        try records.save(recorded, device: keys().deviceID.hexText)
    }

    // Where this Mac last knew one of its machines to be, by its name, its ID or its ID in the store.
    public func lastKnown(_ machine: String) async -> RoamingMachineStatus? {
        guard let bundles else { return nil }
        var found = try? await bundles.machine(named: machine)
        if found == nil { found = await bundles.machine(roamingID: machine) }
        guard let found else { return nil }
        return await kept(found.configuration)
    }

    public func storeID(named name: String) throws -> String {
        guard let id = try stores().first(where: { $0.name == name })?.store else {
            throw ServiceError.roaming(.unknownStore(name))
        }
        return id
    }
}
