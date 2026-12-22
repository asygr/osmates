import CryptoKit
import Foundation
import OSMatesDomain

// A roaming machine's pointer and the objects it names (ADR-0260 points 6 and 14): each write fenced by the ETag of the
// pointer this Mac last wrote or read, an unanswered write kept until a read settles it, and a pointer or a manifest
// older than this Mac saw refused.
extension Roaming {
    struct MachineContext {
        var session: Session
        var record: RoamingMachineState
        // The machine as the person names it.
        let name: String

        var store: String { session.state.name }
        var roamingID: String { record.roamingID }
        var me: String { session.keys.deviceID.hexText }
        var pointerKey: String { RoamingObjectKey.pointer(roamingID) }
        var signer: RoamingSigner { RoamingSigner(session.keys) }

        func standing(of bundle: RoamingBundle?) -> RoamingStanding {
            RoamingStanding(bundle?.configuration.roaming, record: record, me: me)
        }
    }

    enum PointerRead {
        case missing
        case unverified(etag: String, reason: String)
        case accepted(RoamingPointer, SignedRoamingPointer, etag: String)
        // Below the newest this Mac kept, or at its sequence with other bytes.
        case rolledBack(RoamingPointer, SignedRoamingPointer, etag: String)
    }

    enum PointerWrite {
        case landed
        case lost(PointerRead)
    }

    static let largestManifest = 64 << 20

    // MARK: - Records

    // A roster that doesn't verify or went missing leaves a machine to go on under the chain this Mac verified, which
    // a listing reports and the next change puts right; a newer build's roster or a fork stops it. What a join that
    // took a replacing chain left to do ends first.
    func context(_ store: String, roamingID: String, name: String) async throws -> MachineContext {
        var session = try await open(store)
        try await refreshAsMember(&session)
        try await finishRejoin(&session)
        return MachineContext(
            session: session, record: session.state.machine(roamingID) ?? RoamingMachineState(roamingID: roamingID),
            name: name)
    }

    // The rosters read again for a machine's request, which goes on by the ones this Mac holds where the store's are
    // missing or don't verify, and stops where they leave this Mac out.
    func refreshAsMember(_ session: inout Session) async throws {
        switch try await refresh(&session, forChange: false) {
        case .rosterUnverified?, .rosterRollback?, .rosterMissing?, nil: break
        case let problem?: throw ServiceError.roaming(problem)
        }
        _ = try session.member()
    }

    // A machine's record, written alone, so that a session's copy of the store never overwrites it.
    func keep(_ context: MachineContext) throws {
        var recorded = try stores()
        guard let index = recorded.firstIndex(where: { $0.name == context.store }) else {
            throw ServiceError.roaming(.unknownStore(context.store))
        }
        recorded[index].machines.removeAll { $0.roamingID == context.roamingID }
        recorded[index].machines.append(context.record)
        try records.save(recorded, device: keys().deviceID.hexText)
    }

    func forget(_ roamingID: String, in store: String) throws {
        var recorded = try stores()
        guard let index = recorded.firstIndex(where: { $0.name == store }) else { return }
        recorded[index].machines.removeAll { $0.roamingID == roamingID }
        try records.save(recorded, device: keys().deviceID.hexText)
    }

    // MARK: - The pointer

    // The pointer as the store has it, after this Mac's unanswered write is settled: one that carries its writeID is
    // this Mac's, one whose ETag is still its condition gets the same request again, and any other means it can't
    // commit. `settling` false only looks.
    func readPointer(_ context: inout MachineContext, settling: Bool = true) async throws -> PointerRead {
        for _ in 1...Self.attempts {
            let found = try await context.session.store.get(
                context.pointerKey, limit: RoamingObjectKey.smallObjectLimit)
            let read = try pointerRead(found, in: context)
            if settling, let pending = context.record.unresolved.first {
                if case .accepted(let pointer, let signed, let etag) = read, pointer.writeID == pending.writeID {
                    try landed(pointer, signed, etag: etag, kind: pending.kind, in: &context)
                    return read
                }
                if found?.etag == pending.ifMatch {
                    if let etag = try await resend(pending, in: &context) {
                        let signed = try SignedRoamingPointer(json: pending.body)
                        let pointer = try verified(signed, in: context)
                        try landed(pointer, signed, etag: etag, kind: pending.kind, in: &context)
                        return .accepted(pointer, signed, etag: etag)
                    }
                    continue
                }
                context.record.unresolved.removeFirst()
                try keep(context)
            }
            if case .accepted(let pointer, let signed, let etag) = read {
                context.record.highest = max(context.record.highest, pointer.sequence)
                if let kept = context.record.pointer,
                    pointer.sequence < kept.sequence
                        || (pointer.sequence == kept.sequence && signed.sha256 != kept.sha256)
                {
                    try keep(context)
                    let isNew = try noteNow(
                        RoamingSecurityEvent(
                            store: context.store, kind: .pointerRollback,
                            roster: try context.session.chain().newest.number,
                            reason: "sequence \(pointer.sequence) after \(kept.sequence)", roamingID: context.roamingID,
                            sequence: pointer.sequence),
                        once: "pointer \(context.roamingID) \(signed.sha256)", in: &context.session)
                    if isNew {
                        await noteMachine(
                            .roamingRollback(
                                store: context.store, held: kept.sequence, found: pointer.sequence, answered: false),
                            roamingID: context.roamingID)
                    }
                    return .rolledBack(pointer, signed, etag: etag)
                }
                let kept = Self.kept(pointer, signed, etag: etag)
                if let pending = context.record.unresolved.first(where: { $0.writeID == pointer.writeID }) {
                    context.record.wrote(kept, as: pending.kind)
                } else if context.record.pointer?.sha256 == kept.sha256 {
                    context.record.pointer?.etag = etag
                } else {
                    context.record.pointer = kept
                }
                try keep(context)
                readProblems[context.roamingID] = nil
            }
            return read
        }
        throw ServiceError.roaming(
            .storeUnavailable(store: context.store, reason: "\(context.name)'s pointer kept changing"))
    }

    private func pointerRead(_ found: RoamingObject?, in context: MachineContext) throws -> PointerRead {
        guard let found else { return .missing }
        do {
            let signed = try SignedRoamingPointer(json: found.data)
            return .accepted(try verified(signed, in: context), signed, etag: found.etag)
        } catch let problem as JOSE.Problem {
            return .unverified(etag: found.etag, reason: found.withheld.map { "it \($0)" } ?? Self.reason(problem))
        }
    }

    private func verified(_ signed: SignedRoamingPointer, in context: MachineContext) throws -> RoamingPointer {
        try signed.accept(in: context.session.chain(), roamingID: context.roamingID, last: lastSequence(in: context))
    }

    // One above the highest this Mac took always fits: it may read its own next write within the same second.
    private func lastSequence(in context: MachineContext) -> UInt64 {
        max(RoamingPointer.lastSequence(at: clock.date), context.record.highest + 1)
    }

    // The write sent again with its condition and body; nil when the condition failed meanwhile.
    private func resend(_ pending: RoamingMachineState.Unresolved, in context: inout MachineContext) async throws
        -> String?
    {
        do {
            if let ifMatch = pending.ifMatch {
                switch try await replace(context.pointerKey, pending.body, ifMatch: ifMatch, in: &context.session) {
                case .replaced(let etag): return etag
                case .preconditionFailed, .missing: return nil
                }
            }
            switch try await create(
                context.pointerKey, pending.body, in: context.session.store, state: &context.session.state)
            {
            case .created(let etag): return etag
            case .exists: return nil
            }
        } catch ServiceError.roaming(.storeUnavailable) {
            throw ServiceError.roaming(.writeUnresolved(store: context.store, machine: context.name))
        }
    }

    private static func kept(_ pointer: RoamingPointer, _ signed: SignedRoamingPointer, etag: String)
        -> RoamingMachineState.Pointer
    {
        RoamingMachineState.Pointer(
            sequence: pointer.sequence, sha256: signed.sha256, etag: etag, mac: pointer.mac,
            manifest: pointer.manifest, checkpointAt: pointer.checkpointAt)
    }

    private func landed(
        _ pointer: RoamingPointer, _ signed: SignedRoamingPointer, etag: String, kind: RoamingPointerWrite.Kind,
        in context: inout MachineContext
    ) throws {
        context.record.wrote(Self.kept(pointer, signed, etag: etag), as: kind)
        context.record.highest = max(context.record.highest, pointer.sequence)
        context.record.unresolved = []
        let forced = pointer.mac == context.me && (kind == .forcedMove || pointer.forcedFrom != nil)
        if forced {
            context.record.forcedWrite = clock.date
        }
        try keep(context)
        readProblems[context.roamingID] = nil
        if forced {
            forcedWrites[context.roamingID] = clock.now
        }
        audit?.note(
            .roamingPointer(
                RoamingPointerWrite(
                    store: context.store, roamingID: context.roamingID, machine: context.name, kind: kind,
                    sequence: pointer.sequence, manifest: pointer.manifest)))
    }

    // `ifMatch` is the ETag of the pointer this Mac last wrote or read, nil for a create of `roam enable`. Its
    // writeID is kept before the request leaves, and any answer but a 200, a 412 or a 404 leaves it unresolved until a
    // read settles it: a refusal too, since an attempt before it may have reached the store (ADR-0260 point 6).
    func writePointer(
        _ pointer: RoamingPointer, ifMatch: String?, kind: RoamingPointerWrite.Kind, in context: inout MachineContext
    ) async throws -> PointerWrite {
        let signed = try pointer.signed(by: context.signer)
        context.record.unresolved = [
            .init(writeID: pointer.writeID, ifMatch: ifMatch, body: signed.bytes, kind: kind)
        ]
        try keep(context)
        let etag: String?
        do {
            if let ifMatch {
                switch try await replace(context.pointerKey, signed.bytes, ifMatch: ifMatch, in: &context.session) {
                case .replaced(let answered): etag = answered
                case .preconditionFailed: etag = nil
                case .missing:
                    context.record.unresolved = []
                    try keep(context)
                    return .lost(.missing)
                }
            } else {
                switch try await create(
                    context.pointerKey, signed.bytes, in: context.session.store, state: &context.session.state)
                {
                case .created(let answered): etag = answered
                case .exists: etag = nil
                }
            }
        } catch ServiceError.roaming(.storeUnavailable) {
            throw ServiceError.roaming(.writeUnresolved(store: context.store, machine: context.name))
        }
        if let etag {
            try landed(pointer, signed, etag: etag, kind: kind, in: &context)
            return .landed
        }
        let read = try await readPointer(&context)
        if case .accepted(let found, _, _) = read, found.writeID == pointer.writeID {
            return .landed
        }
        return .lost(read)
    }

    // What a request that needs the machine's current disks says where they aren't.
    func refuse(_ standing: RoamingStanding, _ read: PointerRead, in context: MachineContext) throws -> Never {
        switch standing {
        case .fork:
            switch read {
            case .missing: throw ServiceError.roaming(.parked(machine: context.name))
            case .rolledBack:
                let mac = context.record.pointer?.mac.map { macName($0, context) }
                throw ServiceError.roaming(.movedAway(store: context.store, machine: context.name, to: mac))
            case .accepted, .unverified: try movedAway(read, in: context)
            }
        // The move that goes on writes its pointer again over one put back.
        case .arriving:
            switch read {
            case .missing, .accepted, .rolledBack: throw ServiceError.roaming(.parked(machine: context.name))
            case .unverified: try movedAway(read, in: context)
            }
        case .here, .enabling, .parking, .parked:
            switch read {
            case .missing, .accepted: throw ServiceError.roaming(.parked(machine: context.name))
            case .unverified, .rolledBack: try movedAway(read, in: context)
            }
        }
    }

    // What became of the pointer that the machine's Mac meant to replace (ADR-0260 point 6).
    func lost(_ read: PointerRead, in context: MachineContext) throws -> Never {
        if case .missing = read {
            throw ServiceError.roaming(.pointerGone(store: context.store, machine: context.name))
        }
        try movedAway(read, in: context)
    }

    // What a pointer that isn't this Mac's write says to a Mac that held the machine.
    func movedAway(_ read: PointerRead, in context: MachineContext) throws -> Never {
        switch read {
        case .missing:
            throw ServiceError.roaming(
                .storeDamaged(store: context.store, reason: "\(context.name)'s pointer is gone"))
        case .unverified(_, let reason):
            throw ServiceError.roaming(
                .objectUnverified(store: context.store, key: context.pointerKey, reason: reason))
        case .rolledBack(let pointer, _, _):
            throw ServiceError.roaming(
                .rollbackRefused(
                    store: context.store, machine: context.name, held: context.record.pointer?.sequence ?? 0,
                    found: pointer.sequence))
        case .accepted(let pointer, _, _):
            throw ServiceError.roaming(
                .movedAway(store: context.store, machine: context.name, to: pointer.mac.map { macName($0, context) }))
        }
    }

    func macName(_ device: String, _ context: MachineContext) -> String {
        let names = try? context.session.chain().newest.names(
            kid: context.session.keys.recipient.kid, key: context.session.keys.agreementKey)
        return names?[device] ?? device
    }

    // MARK: - Keys

    // Each epoch's key protector this Mac accepts and opens, newest first.
    func storeKeys(_ context: MachineContext) async throws -> [(
        epoch: UInt64, key: Data, protector: RoamingKeyProtector
    )] {
        try await storeEpochs(context).compactMap { found in
            guard let protector = found.accepted, let key = found.key else { return nil }
            return (found.epoch, key, protector)
        }
    }

    struct StoreEpoch {
        let epoch: UInt64
        let etag: String?
        // The one there when it parses, and when this Mac accepts it.
        let protector: RoamingKeyProtector?
        let accepted: RoamingKeyProtector?
        // When this Mac opens it.
        let key: Data?
        // A newer build's, which this build leaves where it is.
        let isNewer: Bool
    }

    // Each epoch with an object in the store, newest first.
    func storeEpochs(_ context: MachineContext) async throws -> [StoreEpoch] {
        let chain = try context.session.chain()
        var found: [StoreEpoch] = []
        for object in try await list(RoamingObjectKey.keyProtectors(context.roamingID), in: context.session) {
            guard let place = RoamingObjectKey.keyProtectorPlace(object.key), place.roamingID == context.roamingID
            else { continue }
            let read = try await read(object.key, in: context.session.store, name: context.store)
            let protector = read.flatMap { try? RoamingKeyProtector(json: $0.data) }
            let accepted = protector.flatMap { protector in
                (try? protector.accept(in: chain, at: context.roamingID, epoch: place.epoch)).map { protector }
            }
            let key = accepted.flatMap {
                try? $0.key(kid: context.session.keys.recipient.kid, key: context.session.keys.agreementKey)
            }
            let isNewer =
                protector == nil
                && read.map {
                    RoamingKeyProtector.isNewerFormat($0.data, in: chain, at: context.roamingID, epoch: place.epoch)
                } == true
            found.append(
                StoreEpoch(
                    epoch: place.epoch, etag: read?.etag, protector: protector, accepted: accepted, key: key,
                    isNewer: isNewer))
        }
        return found.sorted { $0.epoch > $1.epoch }
    }

    // An epoch's key protector, created once. One there that doesn't verify is replaced with If-Match, and read again
    // after any answer but a 200 (ADR-0260 point 14). One sealed for a roster after this Mac's newest has the rosters
    // read again first: anyone with the store's credential can sign one for any number, so one still past the newest
    // is replaced too. The key the store keeps for the epoch, `key` when this one landed.
    func putKeyProtector(_ protector: RoamingKeyProtector, key: Data, in context: inout MachineContext) async throws
        -> Data
    {
        let objectKey = RoamingObjectKey.keyProtector(context.roamingID, epoch: protector.epoch)
        if try await put(objectKey, protector.bytes, in: &context) { return key }
        var followed = false
        for _ in 1...Self.attempts {
            guard let read = try await read(objectKey, in: context.session.store, name: context.store) else {
                if try await put(objectKey, protector.bytes, in: &context) { return key }
                continue
            }
            if !followed, let found = try? RoamingKeyProtector(json: read.data),
                found.roster > (try context.session.chain()).newest.number
            {
                followed = true
                try await refreshAsMember(&context.session)
            }
            let chain = try context.session.chain()
            if let found = try? RoamingKeyProtector(json: read.data),
                (try? found.accept(in: chain, at: context.roamingID, epoch: protector.epoch)) != nil
            {
                return try await storeKeyData(context, epoch: protector.epoch)
            }
            if RoamingKeyProtector.isNewerFormat(read.data, in: chain, at: context.roamingID, epoch: protector.epoch) {
                throw ServiceError.roaming(.keyProtectorTooNew(store: context.store, machine: context.name))
            }
            log("\(objectKey) doesn't verify: this Mac puts its own in its place")
            switch try await replace(objectKey, protector.bytes, ifMatch: read.etag, in: &context.session) {
            case .replaced: return key
            case .preconditionFailed, .missing: continue
            }
        }
        throw ServiceError.roaming(
            .storeUnavailable(
                store: context.store, reason: "\(context.name)'s key in the store kept changing", detail: objectKey))
    }

    func storeKey(_ context: MachineContext, epoch: UInt64) async throws -> MachineKey {
        guard let machineKey = MachineKey(try await storeKeyData(context, epoch: epoch)) else {
            throw ServiceError.tpmKeyUnavailable(machine: context.name)
        }
        return machineKey
    }

    func storeKeyData(_ context: MachineContext, epoch: UInt64) async throws -> Data {
        let key = RoamingObjectKey.keyProtector(context.roamingID, epoch: epoch)
        guard let read = try await read(key, in: context.session.store, name: context.store) else {
            throw ServiceError.roaming(
                .storeDamaged(store: context.store, reason: "\(context.name)'s key is missing", detail: key))
        }
        let chain = try context.session.chain()
        let protector = try checked(context.store, key) { () throws(JOSE.Problem) in
            let protector = try RoamingKeyProtector(json: read.data)
            try protector.accept(in: chain, at: context.roamingID, epoch: epoch)
            return protector
        }
        guard
            let opened = try? protector.key(
                kid: context.session.keys.recipient.kid, key: context.session.keys.agreementKey)
        else { throw ServiceError.roaming(.notARecipient(store: context.store, key: key)) }
        return opened
    }

    // MARK: - Manifests and objects

    // Accepted when a Mac of the newest roster signed it, or a removed Mac whose removal names it or whose digest
    // `vouched` says an accepted pointer or manifest named.
    func manifest(_ digest: String, vouched: Bool, keys: [UInt64: MachineKey] = [:], in context: MachineContext)
        async throws -> RoamingManifest
    {
        try await signedManifest(digest, vouched: vouched, keys: keys, in: context).manifest
    }

    // The manifest and the device ID of the Mac that signed it.
    func signedManifest(_ digest: String, vouched: Bool, keys: [UInt64: MachineKey], in context: MachineContext)
        async throws -> (manifest: RoamingManifest, signer: String)
    {
        let key = RoamingObjectKey.manifest(context.roamingID, digest)
        let object = try await self.object(key, limit: Self.largestManifest, in: context)
        let sealed = try checked(context.store, key) { () throws(JOSE.Problem) in
            let sealed = try SealedManifest(object, digest: digest)
            guard sealed.roamingID == context.roamingID else { throw .mismatched("the manifest is another machine's") }
            return sealed
        }
        let machineKey: MachineKey
        if let known = keys[sealed.epoch] {
            machineKey = known
        } else {
            machineKey = try await storeKey(context, epoch: sealed.epoch)
        }
        let signer = try signer(sealed.signer, of: digest, vouched: vouched, in: context)
        let manifest = try checked(context.store, key) { () throws(JOSE.Problem) in
            try sealed.opened(manifestKey: machineKey.manifestKey, signerKey: signer.key, last: signer.last)
        }
        return (manifest, sealed.signer)
    }

    // The key of the Mac that signed a manifest, and the highest sequence that Mac gave one. Each write goes above the
    // manifest it names, so one that a removed Mac signed above its own pointer says nothing of the machine: it would
    // keep every move refused, past any pointer.
    private func signer(_ device: String, of digest: String, vouched: Bool, in context: MachineContext) throws
        -> (key: P256.Signing.PublicKey, last: UInt64)
    {
        let chain = try context.session.chain()
        let last = lastSequence(in: context)
        let key = RoamingObjectKey.manifest(context.roamingID, digest)
        if let mac = chain.newest.mac(device) {
            return (
                try checked(context.store, key) { () throws(JOSE.Problem) in try mac.signingKey.signingKey() }, last
            )
        }
        for removed in chain.removed where removed.mac.device == device {
            let recorded = removed.machines.first { $0.roamingID == context.roamingID && $0.manifest == digest }
            guard vouched || recorded != nil else { continue }
            return (
                try checked(context.store, key) { () throws(JOSE.Problem) in try removed.mac.signingKey.signingKey() },
                vouched ? last : min(last, recorded?.pointer?.sequence ?? 0)
            )
        }
        throw ServiceError.roaming(
            .objectUnverified(store: context.store, key: key, reason: "no Mac of the store signed it"))
    }

    // Each manifest of the machine this Mac accepts, with its digest and its signer.
    func manifests(in context: MachineContext) async throws -> [(
        digest: String, manifest: RoamingManifest, signer: String
    )] {
        var keys: [UInt64: MachineKey] = [:]
        for found in try await storeKeys(context) {
            keys[found.epoch] = MachineKey(found.key)
        }
        var found: [(digest: String, manifest: RoamingManifest, signer: String)] = []
        let prefix = RoamingObjectKey.manifests(context.roamingID)
        for object in try await list(prefix, in: context.session) {
            let digest = String(object.key.dropFirst(prefix.count))
            guard digest.isASCIIHex(count: 64, allowingUppercase: false),
                let opened = try? await signedManifest(digest, vouched: false, keys: keys, in: context)
            else { continue }
            found.append((digest, opened.manifest, opened.signer))
        }
        return found
    }

    func object(_ key: String, limit: Int, in context: MachineContext) async throws -> Data {
        guard let object = try await context.session.store.get(key, limit: limit) else {
            throw ServiceError.roaming(
                .storeDamaged(store: context.store, reason: "\(RoamingObjectKey.words(key)) is missing", detail: key))
        }
        if let withheld = object.withheld {
            // Named, so that the person finds it at the provider (ADR-0260, Consequences).
            throw ServiceError.roaming(.storeDamaged(store: context.store, reason: "\(key) \(withheld)"))
        }
        return object.data
    }

    // Created once; `exists` is fine, since an object's name is its digest.
    func put(_ key: String, _ data: Data, in context: inout MachineContext) async throws -> Bool {
        switch try await create(key, data, in: context.session.store, state: &context.session.state) {
        case .created: true
        case .exists: false
        }
    }

    // MARK: - Awake

    func holdAwake(_ machine: String) {
        awakeHolds += 1
        if awakeHolds == 1 {
            awake?.prevent(true, reason: "OSMates sends or receives \(machine.prefix(64))'s checkpoint")
        }
    }

    func releaseAwake() {
        awakeHolds -= 1
        if awakeHolds == 0 {
            awake?.prevent(false, reason: "")
        }
    }
}
