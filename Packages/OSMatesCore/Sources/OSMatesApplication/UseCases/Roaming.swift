import CryptoKit
import Foundation
import OSMatesDomain
import Synchronization

// A Mac's stores, its place among their Macs and the machines that roam through them (ADR-0260 points 2 to 15 and 25):
// the write probe, the rosters, the requests to join, the key protectors that follow a roster, the pointer and each
// checkpoint, move and park. The store's requests run one at a time, and the machines' one at a time beside them, so
// that two changes of this Mac never race each other; a race with another Mac is the store's conditional writes'.
public actor Roaming: RoamingService {
    static let attempts = 5

    let deviceKeys: any DeviceKeyStore
    let host: any HostIdentity
    let records: any RoamingRecordStore
    let credentials: any RoamingCredentialStore
    let connector: any RoamingStoreConnector
    let editions: any EditionSource
    let build: String
    let version: String
    let audit: (any AuditRecorder)?
    let bundles: (any RoamingBundles)?
    let chunkCache: (any RoamingChunkCache)?
    let settings: (any RoamingSettings)?
    let clock: RoamingClock
    let awake: (any IdleSleepPrevention)?
    // The libtpms profiles this build's engine reads (ADR-0260 point 8).
    let libtpmsProfiles: Set<String>
    let chunkSize: Int
    // Every Nth checkpoint the engine's marks narrow reads every chunk anyway and compares (ADR-0260 point 18).
    let comparesMarksEvery: Int
    let makeRoamingID: @Sendable () -> String
    private var tail: Task<Void, Never>?
    private var machineTail: Task<Void, Never>?
    private var cachedKeys: DeviceKeys?
    let chains = RosterChains()
    var histories: [String: History] = [:]
    // When this Mac's write of a pointer with `forcedFrom` landed, by roamingID (ADR-0260 point 9 step 6).
    var forcedWrites: [String: Duration] = [:]
    var awakeHolds = 0
    // The machines' requests queued or running, and the roamingIDs a park, a move or a disable holds, which no start
    // takes meanwhile.
    var machineWork = 0
    var holding: Set<String> = []
    // Each machine's queued or running requests, as the person named it.
    var machineRequests: [String: Int] = [:]
    let log: @Sendable (String) -> Void
    // The machines' state events, which a checkpoint at shutdown and the reads of a running machine's pointer follow
    // (ADR-0260 points 9 and 11).
    let stateEvents: AsyncStream<VirtualMachineEvent>
    let stateIncoming: AsyncStream<VirtualMachineEvent>.Continuation
    var runStates: [VirtualMachineID: VirtualMachineState] = [:]
    var runReads: [VirtualMachineID: Task<Void, Never>] = [:]
    // What the status's last read of each machine's pointer found wrong, a pointer gone included, by roamingID, which
    // the listing shows (ADR-0260 point 23).
    var readProblems: [String: RoamingMachineStatus] = [:]

    // `build` names this OSMates build, whose probe runs again once it changes, and `version` is its version, which a
    // manifest's oldest reader is compared with. `comparesMarksEvery` is DiskChanges.comparedEvery of the build.
    public init(
        deviceKeys: any DeviceKeyStore, host: any HostIdentity, records: any RoamingRecordStore,
        credentials: any RoamingCredentialStore, connector: any RoamingStoreConnector, editions: any EditionSource,
        build: String, version: String = "0", audit: (any AuditRecorder)? = nil, bundles: (any RoamingBundles)? = nil,
        chunkCache: (any RoamingChunkCache)? = nil, settings: (any RoamingSettings)? = nil,
        clock: RoamingClock = RoamingClock(ContinuousClock()),
        awake: (any IdleSleepPrevention)? = nil, libtpmsProfiles: Set<String> = [],
        chunkSize: Int = RoamingManifest.chunkSize, comparesMarksEvery: Int = 1,
        makeRoamingID: @escaping @Sendable () -> String = RoamingIDs.make,
        log: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.deviceKeys = deviceKeys
        self.host = host
        self.records = records
        self.credentials = credentials
        self.connector = connector
        self.editions = editions
        self.build = build
        self.version = version
        self.audit = audit
        self.bundles = bundles
        self.chunkCache = chunkCache
        self.settings = settings
        self.clock = clock
        self.awake = awake
        self.libtpmsProfiles = libtpmsProfiles
        self.chunkSize = chunkSize
        self.comparesMarksEvery = max(comparesMarksEvery, 1)
        self.makeRoamingID = makeRoamingID
        self.log = log
        (stateEvents, stateIncoming) = AsyncStream.makeStream(
            of: VirtualMachineEvent.self, bufferingPolicy: .bufferingNewest(2000))
    }

    public func roaming(_ request: RoamingRequest) async throws -> RoamingReply {
        try await roaming(request) { _ in }
    }

    // A long request reports its progress as a job's. A failure's detail, which no surface shows, goes to the log.
    public func roaming(_ request: RoamingRequest, progress: @escaping FileTransfers.Progress) async throws
        -> RoamingReply
    {
        do {
            return try await serving(request, progress: progress)
        } catch let error as ServiceError {
            if let detail = error.explanation.detail {
                log("\(error.description) \(detail)")
            }
            throw error
        }
    }

    private func serving(_ request: RoamingRequest, progress: @escaping FileTransfers.Progress) async throws
        -> RoamingReply
    {
        guard request.machine != nil || request.isAboutMachines else {
            let previous = tail
            let task = Task { () async throws -> RoamingReply in
                await previous?.value
                return try await self.serve(request)
            }
            tail = Task { _ = await task.result }
            return try await task.value
        }
        let machine = request.machine
        if let machine {
            machineRequests[machine, default: 0] += 1
        }
        defer {
            if let machine {
                machineRequests[machine] = machineRequests[machine].flatMap { $0 > 1 ? $0 - 1 : nil }
            }
        }
        return try await onMachineTail { try await self.serveMachines(request, progress: progress) }
    }

    // After the machines' requests before it, which count until they end.
    func onMachineTail<Value: Sendable>(_ body: @escaping @Sendable () async throws -> Value) async throws -> Value {
        let previous = machineTail
        machineWork += 1
        let task = Task { () async throws -> Value in
            await previous?.value
            try Task.checkCancellation()
            return try await body()
        }
        machineTail = Task {
            _ = await task.result
            self.endMachineWork()
        }
        // A job's cancel reaches the request.
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func endMachineWork() {
        machineWork -= 1
    }

    func serve(_ request: RoamingRequest) async throws -> RoamingReply {
        switch request {
        case .addStore(let addition, let secret, let recoveryKey):
            .storeAdded(try await addStore(addition, secret: secret, recoveryKey: recoveryKey))
        case .testStore(let name): .store(try await testStore(name))
        case .removeStore(let name): try await removeStore(name)
        case .replaceCredential(let name, let accessKeyID, let secret):
            .store(try await replaceCredential(name, accessKeyID: accessKeyID, secret: secret))
        case .stores:
            .stores(try stores().map { summary($0, keys: try keys()) })
        case .devices(let store): .devices(try await devices(store: store))
        case .approve(let device, let store, let fingerprint):
            .rosterChanged(try await approve(device, store: store, fingerprint: fingerprint))
        case .removeDevice(let device, let store): .rosterChanged(try await removeDevice(device, store: store))
        case .join(let store, let recoveryKey): .join(try await join(store, recoveryKey: recoveryKey))
        case .replaceRecoveryKey(let store, let secret): .rosterChanged(try await replaceRecoveryKey(store, secret))
        case .useRecoveryKey(let store, let roster): .rosterChanged(try await useRecoveryKey(store, shown: roster))
        case .dismissRecoveryOffer(let store, let roster): try dismissRecoveryOffer(store, roster: roster)
        case .enable, .checkpoint, .park, .moveHere, .prefetch, .status, .disable, .setCheckpointAtShutdown:
            try await serveMachines(request) { _ in }
        }
    }

    // MARK: - Stores

    private func addStore(_ addition: RoamingStoreAddition, secret: String, recoveryKey: Data?) async throws
        -> RoamingStoreAdded
    {
        let name = addition.name
        guard RoamingStoreName.isValid(name) else {
            throw ServiceError.invalidInput(
                "A store's name is 1 to \(RoamingStoreName.longest) letters, digits, -, _ and ., not starting with - or ."
            )
        }
        guard try stores().first(where: { $0.name == name }) == nil else {
            throw ServiceError.invalidInput("This Mac has a store named \(name) already.")
        }
        if let refusal = RoamingEndpoint(addition.location.endpoint).refusal {
            throw ServiceError.roaming(.storeRefused(store: name, status: nil, code: "", reason: refusal))
        }
        try await editions.require(.machineRoaming, .add)
        let credential = RoamingCredential(accessKeyID: addition.accessKeyID, secret: secret)
        let store = try connector.store(at: addition.location, name: name, credential: credential)
        try await RoamingProbe(store: store, name: name).run()
        var state = RoamingStoreState(name: name, location: addition.location, probedBuild: build)
        let keys = try keys()
        if let existing = try await read(RoamingObjectKey.store, in: store, name: name) {
            try await adopt(existing, into: &state, store: store, keys: keys)
            try keep(state, credential: credential)
            return .existing(summary(state, keys: keys))
        }
        guard let recoveryKey else { return .needsRecoveryKey(summary(state, keys: keys)) }
        guard let recovery = RecoveryKey(recoveryKey) else {
            throw ServiceError.invalidInput("A recovery key is 32 bytes.")
        }
        let file = RoamingStoreFile()
        let fileBytes = try file.encoded()
        if case .exists = try await create(RoamingObjectKey.store, fileBytes, in: store, state: &state) {
            guard let found = try await read(RoamingObjectKey.store, in: store, name: name) else {
                throw ServiceError.roaming(
                    .storeDamaged(
                        store: name, reason: "its record went as soon as it was made", detail: RoamingObjectKey.store))
            }
            if (try? RoamingStoreFile(json: found.data))?.store != file.store {
                try await adopt(found, into: &state, store: store, keys: keys)
                try keep(state, credential: credential)
                return .existing(summary(state, keys: keys))
            }
        }
        let first = try Roster.sign(
            Roster.Content(
                store: file.store, number: 1, previous: nil, recovery: RecoveryRecipient(recovery),
                macs: [RoamingMac(keys, approvedBy: nil)], names: [keys.deviceID.hexText: macName]),
            by: [recovery.signingKey])
        state.store = file.store
        if case .exists = try await create(RoamingObjectKey.roster(1), first.bytes, in: store, state: &state),
            try await !Self.isSame(read(RoamingObjectKey.roster(1), in: store, name: name), as: first, after: nil)
        {
            throw ServiceError.roaming(.storeDamaged(store: name, reason: "another roster 1 took this store's place"))
        }
        state.rosters = [first.bytes]
        try keep(state, credential: credential)
        await followRecovery(state, me: keys.deviceID.hexText, chosenHere: true)
        return .created(summary(state, keys: keys))
    }

    // A store found in the prefix: its ID and the rosters as they stand, which a join pins.
    private func adopt(
        _ file: RoamingObject, into state: inout RoamingStoreState, store: any RoamingStore, keys: DeviceKeys
    )
        async throws
    {
        let name = state.name
        let record = try checked(name, RoamingObjectKey.store) { () throws(JOSE.Problem) in
            try RoamingStoreFile(json: file.data)
        }
        guard let first = try await read(RoamingObjectKey.roster(1), in: store, name: name) else {
            throw ServiceError.roaming(.storeDamaged(store: name, reason: "roster 1 is missing"))
        }
        var chain = try checked(name, RoamingObjectKey.roster(1)) { () throws(JOSE.Problem) in
            let roster = try Roster(json: first.data)
            guard roster.store == record.store else { throw .mismatched("roster 1 is another store's") }
            return try RosterChain(first: roster)
        }
        state.store = record.store
        state.rosters = [first.data]
        _ = try await follow(&chain, state: &state, store: store, forChange: false)
        state.rosters = chain.rosters.map(\.bytes)
        let asked = try await read(RoamingObjectKey.request(keys.deviceID.hexText), in: store, name: name)
        state.requested = Self.isRequest(asked, of: RoamingMac(keys, approvedBy: nil))
    }

    private func testStore(_ name: String) async throws -> RoamingStoreSummary {
        var session = try await open(name, probing: false)
        try await RoamingProbe(store: session.store, name: name).run()
        session.state = try probed(name)
        if session.state.store != nil {
            _ = try await refresh(&session, forChange: false)
        }
        return summary(session.state, keys: session.keys)
    }

    // A store whose access key stopped working keeps its machines: the new key passes the probe and opens the store
    // this Mac pinned before it replaces the old one. It opens nothing new, so it needs no edition.
    private func replaceCredential(_ name: String, accessKeyID: String, secret: String) async throws
        -> RoamingStoreSummary
    {
        guard let state = try stores().first(where: { $0.name == name }) else {
            throw ServiceError.roaming(.unknownStore(name))
        }
        let credential = RoamingCredential(accessKeyID: accessKeyID, secret: secret)
        let store = try connector.store(at: state.location, name: name, credential: credential)
        try await RoamingProbe(store: store, name: name).run()
        guard try await holdsStore(state, in: store) else {
            throw ServiceError.roaming(
                .storeRefused(store: name, status: nil, code: "", reason: "that access key opens another store"))
        }
        try credentials.setCredential(credential, store: name)
        return summary(try probed(name), keys: try keys())
    }

    // By `store.json`, or by a roster this Mac holds: someone with the leaked key may have left anything at the first.
    private func holdsStore(_ state: RoamingStoreState, in store: any RoamingStore) async throws -> Bool {
        let found = try await read(RoamingObjectKey.store, in: store, name: state.name)
        if Self.isStoreFile(found, of: state) { return true }
        let chain = try chains.chain(of: state.rosters, store: state.name)
        for held in chain.rosters.reversed() {
            let found = try await read(RoamingObjectKey.roster(held.number), in: store, name: state.name)
            if Self.isSame(found, as: held, after: chain.roster(held.number - 1)) { return true }
        }
        return false
    }

    static func isStoreFile(_ found: RoamingObject?, of state: RoamingStoreState) -> Bool {
        guard let pinned = state.store, let found else { return false }
        return (try? RoamingStoreFile(json: found.data))?.store == pinned
    }

    // The probe's answer, saved on the record as it is now: a refresh while the probe ran may have saved rosters or
    // noted keys since this request read it.
    private func probed(_ name: String) throws -> RoamingStoreState {
        let build = build
        let state = try changeRecord(name) { state in
            state.probedBuild = build
            state.needsProbe = false
        }
        guard let state else { throw ServiceError.roaming(.unknownStore(name)) }
        return state
    }

    private func removeStore(_ name: String) async throws -> RoamingReply {
        guard let state = try stores().first(where: { $0.name == name }) else {
            throw ServiceError.roaming(.unknownStore(name))
        }
        try await editions.require(.machineRoaming, .remove)
        // Without its record a machine here would start nowhere, and what another request began would never end.
        var found: [(name: String, standing: RoamingStanding)] = []
        for record in state.machines {
            guard let bundle = await bundles?.machine(roamingID: record.roamingID),
                let roaming = bundle.configuration.roaming, roaming.store == name
            else { continue }
            found.append((bundle.name, RoamingStanding(roaming, record: record, me: try keys().deviceID.hexText)))
        }
        try Self.refuse(found, before: "removing \(name) from this Mac") { standing, names in
            switch standing {
            case .here: "park or disable \(names)"
            case .enabling: "disable \(names)"
            // Its disks are old: `roam disable` would start them as a machine's.
            case .arriving: "move \(names) here again or delete the copy here"
            case .parking, .parked, .fork: nil
            }
        }
        try credentials.removeCredential(store: name)
        var recorded = try stores()
        for machine in recorded.first(where: { $0.name == name })?.machines ?? [] {
            try? chunkCache?.discardAll(of: machine.roamingID)
        }
        recorded.removeAll { $0.name == name }
        try records.save(recorded, device: keys().deviceID.hexText)
        if settings?.storeRecoveryOffer?.offer.store == name {
            settings?.setStoreRecoveryOffer(nil)
        }
        return .done
    }

    // What the person does first with the machines in each standing, `nil` where nothing waits.
    private static func refuse(
        _ machines: [(name: String, standing: RoamingStanding)], before change: String,
        _ first: (RoamingStanding, String) -> String?
    ) throws {
        let ways = RoamingStanding.allCases.compactMap { standing in
            let names = machines.filter { $0.standing == standing }.map(\.name).sorted()
            return names.isEmpty ? nil : first(standing, names.joined(separator: ", "))
        }
        guard !ways.isEmpty else { return }
        let text = ways.joined(separator: ", and ")
        throw ServiceError.invalidInput("\(text.prefix(1).uppercased())\(text.dropFirst()) before \(change).")
    }

    // MARK: - Macs

    // Every store, or the one named. A store that can't be read is listed as this Mac last verified it, with why.
    private func devices(store name: String?) async throws -> [RoamingDevices] {
        if let name {
            var session = try await open(name)
            let problem = try await refresh(&session, forChange: false)
            return [try await devices(of: session, problem: problem.map { ServiceError.roaming($0).explanation })]
        }
        var listed: [RoamingDevices] = []
        for state in try stores() where state.store != nil {
            do {
                var session = try await open(state.name)
                let problem = try await refresh(&session, forChange: false)
                listed.append(
                    try await devices(of: session, problem: problem.map { ServiceError.roaming($0).explanation }))
            } catch let error as ServiceError {
                listed.append(try held(state, problem: error.explanation))
            }
        }
        return listed
    }

    // The store's Macs as the newest roster this Mac verified names them.
    private func held(_ state: RoamingStoreState, problem: Explanation) throws -> RoamingDevices {
        let keys = try keys()
        let chain = try chains.chain(of: state.rosters, store: state.name)
        return RoamingDevices(
            store: state.name, fingerprint: chain.fingerprint, roster: chain.newest.number,
            thisMac: keys.deviceID.hexText, macs: try Self.macs(of: chain.newest, keys: keys, store: state.name),
            requests: [], problem: problem)
    }

    private static func macs(of roster: Roster, keys: DeviceKeys, store: String) throws -> [RoamingDevice] {
        let names = (try? roster.names(kid: keys.recipient.kid, key: keys.agreementKey)) ?? [:]
        return try roster.macs.map { mac in
            RoamingDevice(
                device: mac.device, name: names[mac.device],
                fingerprint: try Session.fingerprint(of: mac, store: store),
                keyKind: mac.keyKind, approvedBy: mac.approvedBy)
        }
    }

    private func devices(of session: Session, problem: Explanation?) async throws -> RoamingDevices {
        let chain = try session.chain()
        let newest = chain.newest
        let macs = try Self.macs(of: newest, keys: session.keys, store: session.state.name)
        var requests: [RoamingDevice] = []
        for request in try await self.requests(in: session) where newest.mac(request.mac.device) == nil {
            requests.append(
                RoamingDevice(
                    device: request.mac.device,
                    name: try? request.name(kid: session.keys.recipient.kid, key: session.keys.agreementKey),
                    fingerprint: try session.fingerprint(of: request.mac), keyKind: request.mac.keyKind))
        }
        return RoamingDevices(
            store: session.state.name, fingerprint: chain.fingerprint, roster: newest.number,
            thisMac: session.keys.deviceID.hexText, macs: macs, requests: requests, problem: problem)
    }

    // Each request of the store that verifies, for this store.
    private func requests(in session: Session) async throws -> [RoamingJoinRequest] {
        var found: [RoamingJoinRequest] = []
        for object in try await list(RoamingObjectKey.requests, in: session) {
            let device = object.key.dropFirst(RoamingObjectKey.requests.count).dropLast(".json".count)
            guard object.key.hasSuffix(".json"), RoamingIDs.isID(device),
                let read = try await read(object.key, in: session.store, name: session.state.name),
                let request = try? RoamingJoinRequest(json: read.data), request.mac.device == device,
                request.store == session.state.store
            else { continue }
            found.append(request)
        }
        return found
    }

    // The keys approved are the request's while it shows the fingerprint the person confirmed, which covers its
    // device ID too: a request that changed since it was shown names other keys. An approve whose roster landed but
    // whose reseal didn't end runs the reseal again.
    private func approve(_ device: String, store name: String?, fingerprint: String) async throws
        -> RoamingRosterChange
    {
        try await editions.require(.machineRoaming, .add)
        var session = try await open(try storeName(name))
        try await refreshForChange(&session)
        let me = try session.member()
        let previous = try session.chain()
        var mac: RoamingMac
        var requestName: String?
        if let approved = previous.newest.mac(device) {
            mac = approved
        } else {
            guard
                let read = try await read(RoamingObjectKey.request(device), in: session.store, name: session.state.name)
            else { throw ServiceError.invalidInput("\(session.state.name) has no request to join from \(device).") }
            let request = try checked(session.state.name, RoamingObjectKey.request(device)) {
                () throws(JOSE.Problem) in
                let request = try RoamingJoinRequest(json: read.data)
                guard request.mac.device == device, request.store == session.state.store else {
                    throw .mismatched("the request is another Mac's or another store's")
                }
                return request
            }
            requestName = try? request.name(kid: session.keys.recipient.kid, key: session.keys.agreementKey)
            mac = request.mac
            mac.approvedBy = me.device
        }
        guard (try? mac.fingerprint())?.matches(fingerprint) == true else {
            throw ServiceError.invalidInput(
                "\(device)'s request doesn't show the fingerprint \(fingerprint): list the store's Macs again and "
                    + "compare the fingerprint it shows now.")
        }
        let roster =
            if previous.newest.mac(device) != nil {
                previous.newest
            } else {
                try await commit(&session, signers: [session.keys.signingKey], opener: session.opener()) {
                    chain, names in
                    let newest = chain.newest
                    guard newest.mac(device) == nil else { throw CommitEnded() }
                    var names = names
                    names[device] = requestName
                    return Roster.Content(
                        store: newest.store, number: newest.number + 1, previous: newest.sha256,
                        recovery: newest.recovery, macs: newest.macs + [mac], names: names)
                }
            }
        try? await session.store.delete(RoamingObjectKey.request(device))
        let resealing = try await reseal(&session, from: [previous], opener: session.opener())
        return RoamingRosterChange(store: session.state.name, roster: roster.number, resealing: resealing)
    }

    private func removeDevice(_ device: String, store name: String?) async throws -> RoamingRosterChange {
        try await editions.require(.machineRoaming, .remove)
        var session = try await open(try storeName(name))
        try await refreshForChange(&session)
        _ = try session.member()
        guard let removed = try session.chain().newest.mac(device) else {
            throw ServiceError.invalidInput("\(device) is not one of \(session.state.name)'s Macs.")
        }
        // Once out of the roster this Mac can't park: a machine it has would stay here alone.
        if device == session.keys.deviceID.hexText {
            var found: [(name: String, standing: RoamingStanding)] = []
            for record in session.state.machines {
                let bundle = await bundles?.machine(roamingID: record.roamingID)
                found.append(
                    (
                        bundle?.name ?? record.roamingID,
                        RoamingStanding(bundle?.configuration.roaming, record: record, me: device)
                    ))
            }
            try Self.refuse(found, before: "removing this Mac from \(session.state.name)") { standing, names in
                switch standing {
                case .here: "park \(names)"
                case .enabling: "disable \(names)"
                case .arriving: "move \(names) here again and park it"
                case .parking, .parked, .fork: nil
                }
            }
        }
        let signed = try await signedObjects(of: removed, in: session)
        let known = Set(session.state.machines.map(\.roamingID))
        let roster = try await commit(&session, signers: [session.keys.signingKey], opener: session.opener()) {
            chain, names in
            let newest = chain.newest
            guard newest.mac(device) != nil else { throw CommitEnded() }
            let machines = RoamingRemoval.fitting(signed, beside: newest.macs.count, first: known)
            return Roster.Content(
                store: newest.store, number: newest.number + 1, previous: newest.sha256, recovery: newest.recovery,
                macs: newest.macs.filter { $0.device != device }, names: names.filter { $0.key != device },
                removed: RoamingRemoval(device: device, machines: machines))
        }
        return RoamingRosterChange(
            store: session.state.name, roster: roster.number,
            resealing: RecoveryKeyResealing(resealed: 0, notResealed: []))
    }

    // What a roster that removes `mac` keeps accepted of what it signed: each key protector, and each machine's pointer
    // with the manifest it names, that verifies now.
    private func signedObjects(of mac: RoamingMac, in session: Session) async throws -> [RoamingRemoval.Machine] {
        let chain = try session.chain()
        var machines: [String: RoamingRemoval.Machine] = [:]
        var keys: [String] = []
        for roamingID in try await machineIDs(in: session) {
            keys.append(RoamingObjectKey.pointer(roamingID))
            keys += try await list(RoamingObjectKey.keyProtectors(roamingID), in: session).map(\.key)
        }
        for key in keys {
            if let roamingID = RoamingObjectKey.pointerOwner(key) {
                guard let read = try await read(key, in: session.store, name: session.state.name),
                    let signed = try? SignedRoamingPointer(json: read.data), signed.signerKID == mac.signerKID,
                    let pointer = try? signed.accept(
                        in: chain, roamingID: roamingID, last: RoamingPointer.lastSequence(at: clock.date))
                else { continue }
                machines[roamingID, default: RoamingRemoval.Machine(roamingID: roamingID)].pointer = .init(
                    sequence: pointer.sequence, sha256: signed.sha256)
                machines[roamingID]?.manifest = pointer.manifest
                continue
            }
            guard let place = RoamingObjectKey.keyProtectorPlace(key),
                let read = try await read(key, in: session.store, name: session.state.name),
                let protector = try? RoamingKeyProtector(json: read.data), protector.signer == mac.device,
                protector.signerKID == mac.signerKID,
                (try? protector.accept(in: chain, at: place.roamingID, epoch: place.epoch)) != nil
            else { continue }
            machines[place.roamingID, default: RoamingRemoval.Machine(roamingID: place.roamingID)].keyProtectors
                .append(protector.sha256)
        }
        return machines.keys.sorted().compactMap { machines[$0] }
    }

    private func join(_ name: String, recoveryKey: Data?) async throws -> RoamingJoin {
        try await editions.require(.machineRoaming, .add)
        var session = try await open(name)
        if case .rosterReplaced(_, let number)? = try await refresh(&session, forChange: false) {
            guard let recovery = recoveryKey.flatMap(RecoveryKey.init) else {
                throw ServiceError.roaming(
                    recoveryKey == nil
                        ? .rosterReplaced(store: name, number: number) : .recoveryKeyInvalid(store: name))
            }
            try await rejoin(&session, from: number, recovery: RecoveryRecipient(recovery))
        }
        if let recoveryKey {
            guard let recovery = RecoveryKey(recoveryKey) else {
                throw ServiceError.roaming(.recoveryKeyInvalid(store: name))
            }
            try await refreshForChange(&session)
            let me = RoamingMac(session.keys, approvedBy: nil)
            if try session.chain().newest.mac(me.device) == nil {
                guard try session.chain().newest.recovery == RecoveryRecipient(recovery) else {
                    throw ServiceError.roaming(.recoveryKeyInvalid(store: name))
                }
            }
            let macName = self.macName
            let fork = session.state.rejoin?.fork
            let opener = Opener(kid: RecoveryRecipient(recovery).kid, key: recovery.agreementKey)
            let previous = try session.chain()
            let roster = try await commit(&session, signers: [recovery.signingKey], opener: opener) { chain, names in
                let newest = chain.newest
                let ends = fork.map { chain.epochsFrom < $0 } ?? false
                guard newest.mac(me.device) == nil || ends else { throw CommitEnded() }
                guard newest.recovery == RecoveryRecipient(recovery) else {
                    throw ServiceError.roaming(.recoveryKeyInvalid(store: name))
                }
                var names = names
                var macs = newest.macs
                if newest.mac(me.device) == nil {
                    names[me.device] = macName
                    macs.append(me)
                }
                return Roster.Content(
                    store: newest.store, number: newest.number + 1, previous: newest.sha256, recovery: newest.recovery,
                    macs: macs, names: names, endsEpochs: ends)
            }
            try keepRequested(false, in: &session)
            try? await session.store.delete(RoamingObjectKey.request(me.device))
            try await finishRejoin(&session)
            let resealing = try await reseal(&session, from: [previous], opener: opener)
            await followRecovery(session.state, me: me.device, chosenHere: true)
            return .joined(RoamingRosterChange(store: name, roster: roster.number, resealing: resealing))
        }
        let chain = try session.chain()
        if chain.newest.mac(session.keys.deviceID.hexText) != nil {
            try await finishRejoin(&session)
            return .joined(
                RoamingRosterChange(
                    store: name, roster: chain.newest.number,
                    resealing: RecoveryKeyResealing(resealed: 0, notResealed: [])))
        }
        let request = try RoamingJoinRequest.make(session.keys, name: macName, roster: chain.newest)
        try await ask(request, in: &session)
        try keepRequested(true, in: &session)
        return .requested(
            store: name,
            thisMac: RoamingDevice(
                device: request.mac.device, name: macName, fingerprint: try session.fingerprint(of: request.mac),
                keyKind: request.mac.keyKind),
            storeFingerprint: chain.fingerprint)
    }

    // A machine's request may have read the approval before the answer to this one came.
    private func keepRequested(_ requested: Bool, in session: inout Session) throws {
        let (name, me) = (session.state.name, session.keys.deviceID.hexText)
        let state = try changeRecord(name) { state in
            let isIn = (try? chains.chain(of: state.rosters, store: name))?.newest.mac(me) != nil
            state.requested = requested && !isIn
        }
        if let state {
            session.state = state
        }
    }

    // The place is this Mac's alone: anything there but its own request, which may be sealed for an earlier roster, is
    // replaced with it.
    private func ask(_ request: RoamingJoinRequest, in session: inout Session) async throws {
        let key = RoamingObjectKey.request(request.mac.device)
        for _ in 1...Self.attempts {
            if case .created = try await create(key, request.bytes, in: session.store, state: &session.state) { return }
            guard let found = try await read(key, in: session.store, name: session.state.name) else { continue }
            if Self.isRequest(found, of: request.mac) { return }
            log("\(key) isn't this Mac's request: it puts its own in its place")
            if case .replaced = try await replace(key, request.bytes, ifMatch: found.etag, in: &session) { return }
        }
        throw ServiceError.roaming(
            .storeUnavailable(
                store: session.state.name, reason: "this Mac's request to join kept changing", detail: key))
    }

    static func isRequest(_ found: RoamingObject?, of mac: RoamingMac) -> Bool {
        found.flatMap { try? RoamingJoinRequest(json: $0.data) }?.mac == mac
    }

    // Joining again after a replaced roster takes the store's rosters from that one on only with the store's recovery
    // key, as a new Mac's join with it does: the chain from roster 1 verifies and its newest names the key. A newest
    // roster that lets back in a Mac that a chain this Mac held removed from its replaced roster on is refused, whoever
    // signed it. This Mac's records of its machines stay (ADR-0260 point 7), and so do the chains it held, a join that
    // didn't end before included, until `finishRejoin` ends. The join's roster ends every epoch begun before it.
    private func rejoin(_ session: inout Session, from number: UInt64, recovery: RecoveryRecipient) async throws {
        let name = session.state.name
        guard number > 1 else {
            throw ServiceError.roaming(.storeDamaged(store: name, reason: "another roster 1 took this store's place"))
        }
        let held = try session.chain()
        let kept = Array(session.state.rosters.prefix(Int(number - 1)))
        var chain = try checked(name, RoamingObjectKey.roster(1)) { () throws(JOSE.Problem) in
            try RosterChain(bytes: kept)
        }
        var state = session.state
        state.noted = []
        if let problem = try await follow(&chain, state: &state, store: session.store, forChange: false) {
            throw ServiceError.roaming(problem)
        }
        guard chain.newest.recovery == recovery else { throw ServiceError.roaming(.recoveryKeyInvalid(store: name)) }
        let replaced =
            (session.state.rejoin?.replaced ?? [])
            + [RoamingReplacedChain(number: number, rosters: held.rosters.map(\.bytes))]
        for each in replaced {
            let previous = try chains.chain(of: each.rosters, store: name)
            guard !Self.readmits(chain, removedBy: previous, from: each.number) else {
                throw ServiceError.roaming(.rosterReadmits(store: name, number: each.number))
            }
        }
        // A machine's request may have read another roster of the chain this one replaces.
        let taken = try changeRecord(name) { state in
            guard state.rosters == session.state.rosters else { return }
            state.rejoin = RoamingRejoin(replaced: replaced)
            state.rosters = chain.rosters.map(\.bytes)
            state.noted = []
        }
        guard let taken, taken.rosters == chain.rosters.map(\.bytes) else {
            throw ServiceError.roaming(
                .storeUnavailable(store: name, reason: "this Mac read other rosters as it joined"))
        }
        session.state = taken
    }

    // A Mac `held` removed from `number` on is back in the newest roster of `chain`, whatever its device ID: it names
    // its device or a key it held, or a Mac that it, or a Mac it let in, approved from there on. Older rosters may
    // name it, since the person removes it there after `rosterReplaced`.
    static func readmits(_ chain: RosterChain, removedBy held: RosterChain, from number: UInt64) -> Bool {
        let removed = held.removed.filter { $0.roster >= number }.map(\.mac)
        guard !removed.isEmpty else { return false }
        let devices = Set(removed.map(\.device))
        var keys = Set(removed.flatMap { [$0.kid, $0.signerKID] })
        func isRemoved(_ mac: RoamingMac) -> Bool {
            devices.contains(mac.device) || keys.contains(mac.kid) || keys.contains(mac.signerKID)
        }
        for roster in chain.rosters where roster.number >= number {
            guard let before = chain.roster(roster.number - 1) else { continue }
            for mac in roster.macs where before.mac(mac.device) == nil {
                let approver = mac.approvedBy.flatMap { before.mac($0) }
                if isRemoved(mac) || approver.map(isRemoved) == true {
                    keys.formUnion([mac.kid, mac.signerKID])
                }
            }
        }
        return chain.newest.macs.contains(where: isRemoved)
    }

    // A roster that names the new recovery recipient, signed by this Mac and the new key, and every key protector of
    // the store sealed again to it.
    private func replaceRecoveryKey(_ name: String, _ secret: Data) async throws -> RoamingRosterChange {
        try await editions.require(.machineRoaming, .keep)
        guard let recovery = RecoveryKey(secret) else { throw ServiceError.invalidInput("A recovery key is 32 bytes.") }
        var session = try await open(name)
        try await refreshForChange(&session)
        _ = try session.member()
        let recipient = RecoveryRecipient(recovery)
        let previous = try session.chain()
        let roster = try await commit(
            &session, signers: [session.keys.signingKey, recovery.signingKey], opener: session.opener()
        ) { chain, names in
            let newest = chain.newest
            guard newest.recovery != recipient else { throw CommitEnded() }
            return Roster.Content(
                store: newest.store, number: newest.number + 1, previous: newest.sha256, recovery: recipient,
                macs: newest.macs, names: names)
        }
        let resealing = try await reseal(&session, from: [previous], opener: session.opener())
        await followRecovery(session.state, me: session.keys.deviceID.hexText, chosenHere: true)
        return RoamingRosterChange(store: name, roster: roster.number, resealing: resealing)
    }

    // MARK: - Rosters

    // The next roster from the newest, created once: a race lost to another Mac reads its roster and starts again from
    // it, and a create whose answer was lost finds its own bytes.
    @discardableResult
    private func commit(
        _ session: inout Session, signers: [any JOSESigningKey], opener: Opener,
        _ next: (RosterChain, [String: String]) throws -> Roster.Content
    ) async throws -> Roster {
        let name = session.state.name
        for attempt in 1...Self.attempts {
            if attempt > 1 {
                try await refreshForChange(&session)
            }
            var chain = try session.chain()
            let names: [String: String]
            do {
                // Another Mac may have signed anything for a name: carried on, it would fill every roster after it.
                names = try chain.newest.names(kid: opener.kid, key: opener.key).filter { device, name in
                    chain.newest.mac(device) != nil && name.utf8.count <= Roster.longestName
                }
            } catch {
                throw ServiceError.roaming(
                    .notARecipient(store: name, key: RoamingObjectKey.roster(chain.newest.number)))
            }
            let content: Roster.Content
            do {
                content = try next(chain, names)
            } catch is CommitEnded {
                return chain.newest
            }
            let roster = try Roster.sign(content, by: signers)
            guard roster.bytes.count <= RoamingObjectKey.smallObjectLimit else {
                throw ServiceError.roaming(
                    .storeDamaged(store: name, reason: "its rosters name more Macs than one has room for"))
            }
            let key = RoamingObjectKey.roster(roster.number)
            let landed: Bool
            switch try await create(key, roster.bytes, in: session.store, state: &session.state) {
            case .created: landed = true
            case .exists:
                landed = try await Self.isSame(
                    read(key, in: session.store, name: name), as: roster, after: chain.newest)
            }
            guard landed else { continue }
            try chain.append(roster)
            session.state.rosters = chain.rosters.map(\.bytes)
            // A request that ran until the answer came may have kept later rosters, or the chain a join took.
            let rosters = session.state.rosters
            if let state = try changeRecord(name, { if rosters.starts(with: $0.rosters) { $0.rosters = rosters } }) {
                session.state = state
            }
            guard session.state.rosters.starts(with: rosters) else {
                throw ServiceError.roaming(
                    .storeUnavailable(store: name, reason: "a join replaced its rosters meanwhile"))
            }
            return roster
        }
        throw ServiceError.roaming(.storeUnavailable(store: name, reason: "other Macs kept changing its roster"))
    }

    func refreshForChange(_ session: inout Session) async throws {
        if let problem = try await refresh(&session, forChange: true) {
            throw ServiceError.roaming(problem)
        }
        try await restoreStoreFile(&session)
    }

    // `store.json` is unsigned, and a new Mac reads it first: what isn't the store's own there is replaced as a lost
    // roster is put back. A race with another Mac that does the same is left to it.
    private func restoreStoreFile(_ session: inout Session) async throws {
        let key = RoamingObjectKey.store
        let found = try await read(key, in: session.store, name: session.state.name)
        guard let store = session.state.store, !Self.isStoreFile(found, of: session.state) else { return }
        log("\(key) isn't \(session.state.name)'s own: this Mac puts it back")
        let bytes = try RoamingStoreFile(store: store).encoded()
        if let found {
            _ = try await replace(key, bytes, ifMatch: found.etag, in: &session)
        } else {
            _ = try await create(key, bytes, in: session.store, state: &session.state)
        }
    }

    // The rosters after the newest this Mac holds, each taken once it verifies. Nil when the store is as this Mac
    // holds it, or a change put it right; otherwise what a listing shows and a change refuses.
    func refresh(_ session: inout Session, forChange: Bool) async throws -> RoamingProblem? {
        var chain = try session.chain()
        let before = session.state
        let problem = try await follow(&chain, state: &session.state, store: session.store, forChange: forChange)
        let grew = session.state.rosters.count != chain.rosters.count
        if grew {
            session.state.rosters = chain.rosters.map(\.bytes)
            if chain.newest.mac(session.keys.deviceID.hexText) != nil {
                session.state.requested = false
            }
        }
        let after = session.state
        if after != before {
            // On the record as it is now: a join that ended meanwhile keeps the chain it took.
            let state = try changeRecord(after.name) { state in
                state.noted.subtract(before.noted.subtracting(after.noted))
                state.noted.formUnion(after.noted.subtracting(before.noted))
                if grew, after.rosters.starts(with: state.rosters) {
                    state.rosters = after.rosters
                    state.requested = after.requested
                }
            }
            session.state = state ?? after
        }
        if grew {
            await followRecovery(session.state, me: session.keys.deviceID.hexText, chosenHere: false)
        }
        return problem
    }

    // The rosters after the newest this Mac holds, each taken once it verifies; a missing one with a later roster of
    // the store there is a deletion, never the chain's end. Before a change deletes one that doesn't verify, the
    // roster it follows must be the store's. A change also puts back every roster this Mac holds that the store lost.
    private func follow(
        _ chain: inout RosterChain, state: inout RoamingStoreState, store: any RoamingStore, forChange: Bool
    ) async throws -> RoamingProblem? {
        let name = state.name
        var attempts = 0
        // The slots of rosters this Mac holds that read missing, once the rosters it holds were read.
        var missing: Set<UInt64>?
        var junk = false
        while true {
            let next = chain.newest.number + 1
            let key = RoamingObjectKey.roster(next)
            guard let found = try await read(key, in: store, name: name) else {
                let listed = try await store.list(RoamingObjectKey.rosters)
                // Another Mac's roster, created between the read and the listing, is read again.
                if listed.contains(where: { RoamingObjectKey.rosterNumber($0.key) == next }) {
                    attempts += 1
                    guard attempts < Self.attempts else {
                        throw ServiceError.roaming(
                            .storeUnavailable(store: name, reason: "other Macs kept changing its roster"))
                    }
                    continue
                }
                let later = listed.filter { (RoamingObjectKey.rosterNumber($0.key) ?? 0) > next }
                guard !later.isEmpty else { break }
                // A replaced roster is a fork, whatever is listed after it.
                if let problem = try await checkHeld(
                    chain, state: &state, store: store, forChange: forChange, missing: &missing)
                {
                    return problem
                }
                switch try await laterRosters(later, after: chain, state: &state, store: store, forChange: forChange) {
                case .roster:
                    note(
                        .init(store: name, kind: .rosterRollback, roster: next, reason: "a later roster is there"),
                        once: "missing \(next)", in: &state)
                    return .rosterMissing(store: name, number: next)
                case .junk:
                    junk = !forChange
                case .nothing:
                    break
                }
                break
            }
            do {
                try chain.append(try Roster(json: found.data))
                continue
            } catch {
                // A newer build's roster, which a Mac or the recovery key of the roster before signed, stays.
                if Roster.isNewerFormat(found.data, after: chain.newest) {
                    return .rosterTooNew(store: name, number: next)
                }
                let reason = Self.reason(error)
                note(
                    .init(store: name, kind: .rosterUnverified, roster: next, reason: reason),
                    once: "unverified \(next) \(Self.digest(of: found))", in: &state)
                // A replaced roster is a fork, whatever doesn't follow it.
                if let problem = try await checkHeld(
                    chain, state: &state, store: store, forChange: forChange, missing: &missing)
                {
                    return problem
                }
                guard forChange else { return .rosterUnverified(store: name, number: next, reason: reason) }
                // Another Mac's roster created since the read is read again, not deleted.
                if try await deleteRoster(key, read: found, store: store, name: name) {
                    note(.init(store: name, kind: .rosterDeleted, roster: next, reason: reason), in: &state)
                }
                // Once it is gone, a later roster of the store says that one stood here: its place isn't this Mac's.
                attempts += 1
                guard attempts < Self.attempts else {
                    throw ServiceError.roaming(
                        .storeUnavailable(store: name, reason: "other Macs kept changing its roster"))
                }
                continue
            }
        }
        if missing == nil,
            let problem = try await checkHeld(
                chain, state: &state, store: store, forChange: forChange, missing: &missing)
        {
            return problem
        }
        if forChange, let problem = try await restore(chain, missing: missing ?? [], store: store, state: &state) {
            return problem
        }
        if !junk {
            state.noted = []
        }
        return nil
    }

    private enum LaterRosters {
        case roster
        case junk
        case nothing
    }

    // What is listed past the next roster: one roster of the store makes the missing one a deletion. Anything else
    // there is no roster of the store, which only someone with its credential puts there: a listing goes past it,
    // and a change deletes it, as it deletes one that doesn't verify.
    private func laterRosters(
        _ later: [RoamingListedObject], after chain: RosterChain, state: inout RoamingStoreState,
        store: any RoamingStore, forChange: Bool
    ) async throws -> LaterRosters {
        let name = state.name
        var found = LaterRosters.nothing
        let numbered = later.compactMap { listed in RoamingObjectKey.rosterNumber(listed.key).map { ($0, listed) } }
        for (number, listed) in numbered.sorted(by: { $0.0 < $1.0 }) {
            guard let read = try await read(listed.key, in: store, name: name) else { continue }
            if Roster.isLater(read.data, at: number, in: chain) { return .roster }
            let reason = "it isn't a roster of the store at its number"
            note(
                .init(store: name, kind: .rosterUnverified, roster: number, reason: reason),
                once: "unverified \(number) \(Self.digest(of: read))", in: &state)
            found = .junk
            guard forChange else { continue }
            guard try await deleteRoster(listed.key, read: read, store: store, name: name) else {
                if let again = try await self.read(listed.key, in: store, name: name),
                    Roster.isLater(again.data, at: number, in: chain)
                {
                    return .roster
                }
                continue
            }
            note(.init(store: name, kind: .rosterDeleted, roster: number, reason: reason), in: &state)
        }
        return found
    }

    // The rosters this Mac holds as the store has them, read from the newest down until one is in place: another
    // roster that verifies in a slot this Mac holds is `rosterReplaced`, whatever stands above it. Nil when the newest
    // is in place, or for a change when those above the first in place are missing or don't verify: once no slot
    // below is replaced, the ones that don't verify are deleted, and the change puts back the ones verified. A change
    // reads on below the first in place, since a new Mac reads from roster 1; a replaced one there goes unseen, and
    // the slots below the one in place stay as they are. The slots that read missing, or whose roster it deleted, join
    // `missing`.
    private func checkHeld(
        _ chain: RosterChain, state: inout RoamingStoreState, store: any RoamingStore, forChange: Bool,
        missing: inout Set<UInt64>?
    ) async throws -> RoamingProblem? {
        let name = state.name
        let newest = chain.newest.number
        var number = newest
        var newestMissing = false
        var lost = missing ?? []
        var unverified: [(number: UInt64, read: RoamingObject)] = []
        // What stood above the first in place, once one is.
        var above: (lost: Set<UInt64>, unverified: Int)?
        while let held = chain.roster(number) {
            let key = RoamingObjectKey.roster(number)
            let found = try await read(key, in: store, name: name)
            if Self.isSame(found, as: held, after: chain.roster(number - 1)) {
                guard forChange else { break }
                above = above ?? (lost, unverified.count)
            } else if let found {
                if Self.replaces(found, held, in: chain) {
                    if let above {
                        lost = above.lost
                        unverified.removeSubrange(above.unverified...)
                        break
                    }
                    note(
                        .init(store: name, kind: .rosterReplaced, roster: number, reason: "another roster verifies"),
                        once: "replaced \(number) \(Self.digest(of: found))", in: &state)
                    return .rosterReplaced(store: name, number: number)
                }
                note(
                    .init(store: name, kind: .rosterUnverified, roster: number, reason: "it isn't the one verified"),
                    once: "unverified \(number) \(Self.digest(of: found))", in: &state)
                unverified.append((number, found))
            } else {
                lost.insert(number)
                newestMissing = newestMissing || number == newest
            }
            number -= 1
        }
        if let top = unverified.first {
            guard forChange else {
                return top.number == newest
                    ? .rosterUnverified(store: name, number: newest, reason: "it isn't the roster this Mac verified")
                    : .rosterRollback(store: name, held: newest)
            }
            for (number, read) in unverified {
                guard try await deleteRoster(RoamingObjectKey.roster(number), read: read, store: store, name: name)
                else {
                    throw ServiceError.roaming(
                        .storeUnavailable(store: name, reason: "other Macs kept changing its roster"))
                }
                lost.insert(number)
            }
        }
        missing = lost
        guard newestMissing else { return nil }
        note(
            .init(store: name, kind: .rosterRollback, roster: newest, reason: "the newest roster is missing"),
            once: "rollback \(newest)", in: &state)
        return forChange ? nil : .rosterRollback(store: name, held: newest)
    }

    // Another roster than `held` in its slot, that verifies there.
    static func replaces(_ found: RoamingObject, _ held: Roster, in chain: RosterChain) -> Bool {
        guard let other = try? Roster(json: found.data), other.sha256 != held.sha256 else { return false }
        if let before = chain.roster(held.number - 1) {
            return (try? other.verify(after: before)) != nil
        }
        return (try? other.verifyFirst()) != nil
    }

    // Deleted only while it is still the roster this Mac read: one another Mac created since stays.
    private func deleteRoster(_ key: String, read: RoamingObject, store: any RoamingStore, name: String) async throws
        -> Bool
    {
        guard let again = try await self.read(key, in: store, name: name),
            Self.digest(of: again) == Self.digest(of: read)
        else { return false }
        try await store.delete(key)
        return true
    }

    // What a roster's signatures cover, or its bytes when it isn't one: the same for every serialization of it. One
    // the store gave no bytes of has its ETag.
    static func digest(of found: RoamingObject) -> String {
        guard found.withheld == nil else { return found.etag }
        return (try? JWS.General(json: found.data))?.digest ?? sha256(found.data)
    }

    // The roster this Mac verified, as the store may serialize it again: its payload, and signatures that verify.
    static func isSame(_ found: RoamingObject?, as roster: Roster, after previous: Roster?) -> Bool {
        guard let data = found?.data, let read = try? Roster(json: data), read.sha256 == roster.sha256 else {
            return false
        }
        if let previous {
            return (try? read.verify(after: previous)) != nil
        }
        return (try? read.verifyFirst()) != nil
    }

    // Every roster this Mac holds that the store lacks, wherever it was in the chain, put back before a change: the
    // slots `checkHeld` read `missing`. A slot that another Mac's roster took meanwhile, one that verifies there, is
    // `rosterReplaced`.
    private func restore(
        _ chain: RosterChain, missing: Set<UInt64>, store: any RoamingStore, state: inout RoamingStoreState
    ) async throws -> RoamingProblem? {
        let name = state.name
        var restored = 0
        for roster in chain.rosters where missing.contains(roster.number) {
            let key = RoamingObjectKey.roster(roster.number)
            switch try await create(key, roster.bytes, in: store, state: &state) {
            case .created:
                restored += 1
            case .exists:
                guard let found = try await read(key, in: store, name: name), Self.replaces(found, roster, in: chain)
                else { continue }
                note(
                    .init(store: name, kind: .rosterReplaced, roster: roster.number, reason: "another roster verifies"),
                    once: "replaced \(roster.number) \(Self.digest(of: found))", in: &state)
                return .rosterReplaced(store: name, number: roster.number)
            }
        }
        if restored > 0 {
            note(
                .init(store: name, kind: .rostersRestored, roster: chain.newest.number, reason: "\(restored) put back"),
                in: &state)
        }
        return nil
    }

    // An event noted on the store's record as it is now, which the session then takes: a request that ran meanwhile
    // may have saved rosters or noted keys since this one read it.
    @discardableResult
    func noteNow(_ event: RoamingSecurityEvent, once key: String? = nil, in session: inout Session) throws -> Bool {
        var isNew = false
        if let state = try changeRecord(session.state.name, { isNew = note(event, once: key, in: &$0) }) {
            session.state = state
        }
        return isNew
    }

    // An event that lasts, such as a roster that doesn't verify, is recorded once until the store is as this Mac
    // verified it again; what this Mac did about it is recorded each time.
    @discardableResult
    func note(_ event: RoamingSecurityEvent, once key: String? = nil, in state: inout RoamingStoreState) -> Bool {
        if let key {
            guard state.noted.insert(key).inserted else { return false }
        }
        audit?.note(.roamingSecurity(event))
        return true
    }

    // An event of the library's machine that roams as `roamingID`, which the listing and the notices take.
    func noteMachine(_ event: VirtualMachineEvent.Kind, roamingID: String) async {
        guard let bundles, let bundle = await bundles.machine(roamingID: roamingID) else { return }
        await bundles.note(event, of: bundle.configuration.id)
    }

    // MARK: - Key protectors

    // Each key protector of the store sealed again for the newest roster, once the chain accepts it or a chain of
    // `previous` did, as before a new recovery key; opened with `opener` and signed by this Mac, with If-Match; a race
    // reads it again. One only a chain a rejoin replaced accepted begins before `fork`, at the last roster the chains
    // share or earlier.
    private func reseal(
        _ session: inout Session, from previous: [RosterChain], opener: Opener, fork: UInt64? = nil
    ) async throws -> RecoveryKeyResealing {
        let chain = try session.chain()
        let newest = chain.newest
        var resealed = 0
        var notResealed: [String] = []
        var protectors: [RoamingListedObject] = []
        for roamingID in try await machineIDs(in: session) {
            protectors += try await list(RoamingObjectKey.keyProtectors(roamingID), in: session)
        }
        for object in protectors {
            guard let place = RoamingObjectKey.keyProtectorPlace(object.key) else { continue }
            var done = false
            for _ in 1...3 where !done {
                guard let read = try await read(object.key, in: session.store, name: session.state.name) else {
                    done = true
                    break
                }
                guard let protector = try? RoamingKeyProtector(json: read.data) else { break }
                let current = (try? protector.accept(in: chain, at: place.roamingID, epoch: place.epoch)) != nil
                if current, protector.roster == newest.number {
                    done = true
                    break
                }
                var began = protector.began
                if !current {
                    let accepted = previous.contains { held in
                        (try? protector.accept(in: held, at: place.roamingID, epoch: place.epoch)) != nil
                    }
                    guard accepted else { break }
                    if let fork {
                        began = min(began, fork - 1)
                    }
                }
                guard let key = try? protector.key(kid: opener.kid, key: opener.key) else { break }
                let sealed = try RoamingKeyProtector.seal(
                    key, roamingID: place.roamingID, epoch: place.epoch, began: began, for: newest,
                    signedBy: RoamingSigner(session.keys))
                switch try await replace(object.key, sealed.bytes, ifMatch: read.etag, in: &session) {
                case .replaced:
                    resealed += 1
                    done = true
                case .preconditionFailed, .missing:
                    continue
                }
            }
            if !done {
                notResealed.append(place.roamingID)
            }
        }
        return RecoveryKeyResealing(resealed: resealed, notResealed: Array(Set(notResealed)).sorted())
    }

    // What a join that took a replacing chain leaves to do, in order, until the record clears (ADR-0260 points 7 and
    // 15). Each step reads what the store has and does only what is left, so a retry from any point ends the job.
    func finishRejoin(_ session: inout Session) async throws {
        guard let rejoin = session.state.rejoin, let fork = rejoin.fork else { return }
        // 1. A roster from the fork on ends every epoch begun before it, before any of them is sealed for the new chain:
        //    a Mac only a replaced chain named may hold their keys. The join's own roster does it, unless it stopped
        //    before it.
        if try session.chain().epochsFrom < fork {
            try await commit(&session, signers: [session.keys.signingKey], opener: session.opener()) { chain, names in
                guard chain.epochsFrom < fork else { throw CommitEnded() }
                let newest = chain.newest
                return Roster.Content(
                    store: newest.store, number: newest.number + 1, previous: newest.sha256, recovery: newest.recovery,
                    macs: newest.macs, names: names, endsEpochs: true)
            }
        }
        // 2. The epochs only those chains accepted, sealed again for the new one, for the checkpoints sent in them.
        let replaced = try rejoin.replaced.map { try chains.chain(of: $0.rosters, store: session.state.name) }
        _ = try await reseal(&session, from: replaced, opener: session.opener(), fork: fork)
        // 3. The record clears, as it is now: a second fork may have added a chain since.
        let state = try changeRecord(session.state.name) { state in
            if state.rejoin == rejoin {
                state.rejoin = nil
            }
        }
        session.state.rejoin = state?.rejoin
    }

    // MARK: - Sessions

    struct Session {
        var state: RoamingStoreState
        let store: any RoamingStore
        let keys: DeviceKeys
        let chains: RosterChains

        func chain() throws -> RosterChain {
            try chains.chain(of: state.rosters, store: state.name)
        }

        // This Mac in the newest roster.
        func member() throws -> RoamingMac {
            guard let mac = try chain().newest.mac(keys.deviceID.hexText) else {
                throw ServiceError.roaming(.deviceNotApproved(store: state.name))
            }
            return mac
        }

        func opener() -> Opener {
            Opener(kid: keys.recipient.kid, key: keys.agreementKey)
        }

        func fingerprint(of mac: RoamingMac) throws -> DeviceFingerprint {
            try Self.fingerprint(of: mac, store: state.name)
        }

        static func fingerprint(of mac: RoamingMac, store: String) throws -> DeviceFingerprint {
            do {
                return try mac.fingerprint()
            } catch {
                throw ServiceError.roaming(
                    .objectUnverified(store: store, key: RoamingObjectKey.request(mac.device), reason: "its keys"))
            }
        }
    }

    // The chains this Mac verified, the last few of each store: a request verifies only the rosters new since, not the
    // whole chain at each use.
    final class RosterChains: Sendable {
        private struct Verified {
            var rosters: [Data]
            var chain: RosterChain
        }

        private static let mostKept = 4
        private let verified = Mutex<[String: [Verified]]>([:])

        func chain(of rosters: [Data], store: String) throws -> RosterChain {
            let known = verified.withLock { kept in
                kept[store]?.filter { rosters.starts(with: $0.rosters) }.max { $0.rosters.count < $1.rosters.count }
            }
            if let known, known.rosters.count == rosters.count { return known.chain }
            let chain: RosterChain
            do {
                if var extended = known?.chain {
                    for roster in rosters.dropFirst(known?.rosters.count ?? 0) {
                        try extended.append(Roster(json: roster))
                    }
                    chain = extended
                } else {
                    chain = try RosterChain(bytes: rosters)
                }
            } catch {
                throw ServiceError.roaming(.storeDamaged(store: store, reason: "this Mac's rosters don't verify"))
            }
            verified.withLock { kept in
                var all = kept[store] ?? []
                all.append(Verified(rosters: rosters, chain: chain))
                if all.count > Self.mostKept {
                    all.removeFirst()
                }
                kept[store] = all
            }
            return chain
        }
    }

    struct Opener {
        let kid: String
        let key: any JOSEAgreementKey
    }

    // A change already made, by this Mac or another.
    struct CommitEnded: Error {}

    // A recorded store, its probe run first when this build hasn't passed it or a write answered what the client
    // doesn't expect.
    func open(_ name: String, probing: Bool = true) async throws -> Session {
        guard let state = try stores().first(where: { $0.name == name }) else {
            throw ServiceError.roaming(.unknownStore(name))
        }
        guard let credential = try credentials.credential(store: name) else {
            throw ServiceError.roaming(
                .storeRefused(store: name, status: nil, code: "", reason: "this Mac keeps no access key for it"))
        }
        var session = Session(
            state: state, store: try connector.store(at: state.location, name: name, credential: credential),
            keys: try keys(), chains: chains)
        if probing, session.state.needsProbe || session.state.probedBuild != build {
            try await RoamingProbe(store: session.store, name: name).run()
            session.state = try probed(name)
        }
        guard session.state.store != nil, !session.state.rosters.isEmpty else {
            throw ServiceError.roaming(.storeDamaged(store: name, reason: "this Mac holds none of its rosters"))
        }
        return session
    }

    func storeName(_ name: String?) throws -> String {
        if let name { return name }
        let recorded = try stores()
        guard recorded.count == 1, let only = recorded.first else {
            throw ServiceError.invalidInput(
                recorded.isEmpty ? "This Mac has no store." : "Name the store: this Mac has \(recorded.count).")
        }
        return only.name
    }

    func keys() throws -> DeviceKeys {
        if let cachedKeys { return cachedKeys }
        let keys = try deviceKeys.deviceKeys()
        cachedKeys = keys
        return keys
    }

    func stores() throws -> [RoamingStoreState] {
        try records.stores(device: keys().deviceID.hexText)
    }

    private func keep(_ state: RoamingStoreState, credential: RoamingCredential) throws {
        try credentials.setCredential(credential, store: state.name)
        try save(state)
    }

    // A change to the store's record as it is now rather than to a session's copy, nil once the record is gone.
    @discardableResult
    func changeRecord(_ name: String, _ body: (inout RoamingStoreState) -> Void) throws -> RoamingStoreState? {
        guard var state = try stores().first(where: { $0.name == name }) else { return nil }
        body(&state)
        try save(state)
        return state
    }

    // The store's own record; its machines' are `keep(machine:)`'s, which a session's copy never overwrites.
    func save(_ state: RoamingStoreState) throws {
        var recorded = try stores()
        if let index = recorded.firstIndex(where: { $0.name == state.name }) {
            var state = state
            state.machines = recorded[index].machines
            recorded[index] = state
        } else {
            recorded.append(state)
        }
        try records.save(recorded, device: keys().deviceID.hexText)
    }

    private func summary(_ state: RoamingStoreState, keys: DeviceKeys) -> RoamingStoreSummary {
        let chain = try? chains.chain(of: state.rosters, store: state.name)
        return RoamingStoreSummary(
            name: state.name, location: state.location, fingerprint: chain?.fingerprint, roster: chain?.newest.number,
            joined: chain?.newest.mac(keys.deviceID.hexText) != nil, requested: state.requested)
    }

    // Cut to what a roster keeps, by its UTF-8 bytes and on a character's edge.
    var macName: String {
        var name = ""
        for character in host.computerName ?? "" {
            guard name.utf8.count + character.utf8.count <= Roster.longestName else { break }
            name.append(character)
        }
        return name.isEmpty ? "Mac" : name
    }

    // MARK: - The store's calls

    func read(_ key: String, in store: any RoamingStore, name: String) async throws -> RoamingObject? {
        try await store.get(key, limit: RoamingObjectKey.smallObjectLimit)
    }

    func list(_ prefix: String, in session: Session) async throws -> [RoamingListedObject] {
        try await session.store.list(prefix)
    }

    // The machines with objects in the store, from one listing of their prefixes, however many chunks each holds.
    func machineIDs(in session: Session) async throws -> [String] {
        try await session.store.folders(RoamingObjectKey.machines).compactMap { folder in
            let id = folder.dropFirst(RoamingObjectKey.machines.count).dropLast()
            return RoamingIDs.isID(id) ? String(id) : nil
        }
    }

    // A conditional write the store answers with a 400 or a 501 runs the probe at the next request (ADR-0260 point 4).
    func create(_ key: String, _ data: Data, in store: any RoamingStore, state: inout RoamingStoreState)
        async throws -> RoamingCreate
    {
        do {
            return try await store.create(key, data)
        } catch ServiceError.roaming(let problem) where problem.isConditionRefused {
            state.needsProbe = true
            try changeRecord(state.name) { $0.needsProbe = true }
            throw ServiceError.roaming(problem)
        }
    }

    func replace(_ key: String, _ data: Data, ifMatch etag: String, in session: inout Session) async throws
        -> RoamingReplace
    {
        do {
            return try await session.store.replace(key, data, ifMatch: etag)
        } catch ServiceError.roaming(let problem) where problem.isConditionRefused {
            session.state.needsProbe = true
            try changeRecord(session.state.name) { $0.needsProbe = true }
            throw ServiceError.roaming(problem)
        }
    }

    func checked<T>(_ store: String, _ key: String, _ body: () throws(JOSE.Problem) -> T) throws -> T {
        do {
            return try body()
        } catch {
            throw ServiceError.roaming(.objectUnverified(store: store, key: key, reason: Self.reason(error)))
        }
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).hexText
    }

    static func reason(_ error: any Error) -> String {
        switch error as? JOSE.Problem {
        case .malformed(let what)?: what
        case .unsupported(let what)?: "it uses \(what), which this build doesn't take"
        case .badSignature?: "no key it may be signed by signed it"
        case .notARecipient?: "it isn't sealed to this Mac"
        case .undecryptable?: "it doesn't open"
        case .mismatched(let what)?: what
        case nil: String(describing: error)
        }
    }
}
