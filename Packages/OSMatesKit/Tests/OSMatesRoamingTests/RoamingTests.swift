import CryptoKit
import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesTesting
import Testing

@testable import OSMatesImages

// Stores and their Macs, each Mac's osmatesd over the S3 client and a bucket in the test process: the write probe, a
// store's making, joining and approving, races between Macs, and rosters that someone with the store's credential
// deleted, replaced or forged (ADR-0260 points 2 to 7, 14 and 15).
@Suite(.timeLimit(.minutes(1))) struct RoamingTests {
    static let prefix = "osmates"

    // The S3 client over the fake buckets, with no URLSession: every URLSession request of a process takes one lock of
    // AppSSO's, so these tests' thousands held up every other test that downloads. S3ClientTests goes through one.
    static let stores = S3RoamingStores(backoff: .zero) { try answer($0, within: $1) }

    static func answer(_ request: URLRequest, within bounds: BoundedExchange) throws -> (Data, HTTPURLResponse) {
        try Task.checkCancellation()
        let (body, response) = try FakeS3.exchange(request)
        let bound = (200..<300).contains(response.statusCode) ? bounds.limit : bounds.errorLimit
        guard body.count <= bound else { throw bounds.overflow(response, bound) }
        return (body, response)
    }

    // One Mac: its keys, records, credentials, trail, library and clock. A machine library of its own takes the place
    // of the bundles in memory.
    final class Mac: Sendable {
        let keys: FakeDeviceKeyStore
        let records: FakeRoamingRecords
        let credentials: FakeRoamingCredentials
        let audit = FakeAuditRecorder()
        let library = FakeRoamingBundles()
        let chunks = FakeRoamingChunkCache()
        let clock = ManualClock()
        let awake = FakeIdleSleepPrevention()
        let settings: FakeRoamingSettings
        let edition: FakeEditionSource
        let logged = Locked<[String]>([])
        let roaming: Roaming

        init(
            _ name: String, edition: Entitlement = .pro(), build: String = "1.0.0", version: String = "1.0.0",
            keptCheckpoints: Int = 7, comparesMarksEvery: Int = 1, keys: FakeDeviceKeyStore = FakeDeviceKeyStore(),
            bundles: (any RoamingBundles)? = nil, stores: S3RoamingStores = RoamingTests.stores,
            makeRoamingID: @escaping @Sendable () -> String = RoamingIDs.make, after stopped: Mac? = nil
        ) {
            self.keys = keys
            records = stopped?.records ?? FakeRoamingRecords()
            credentials = stopped?.credentials ?? FakeRoamingCredentials()
            self.edition = FakeEditionSource(edition)
            settings = FakeRoamingSettings(keptCheckpoints: keptCheckpoints)
            roaming = Roaming(
                deviceKeys: keys, host: FakeHostIdentity(computerName: name), records: records,
                credentials: credentials,
                connector: stores,
                editions: Editions.over(self.edition), build: build, version: version, audit: audit,
                bundles: bundles ?? library, chunkCache: chunks,
                settings: settings, clock: Self.dated(clock), awake: awake, libtpmsProfiles: ["default-v1"],
                chunkSize: RoamingMachineTests.chunk, comparesMarksEvery: comparesMarksEvery,
                makeRoamingID: makeRoamingID
            ) { [logged] line in logged.withLock { $0.append(line) } }
        }

        // The Mac's clock moves with the test's too.
        private static func dated(_ clock: ManualClock) -> RoamingClock {
            RoamingClock(clock) { Date(timeIntervalSince1970: 1_790_000_000 + clock.now.offset / .seconds(1)) }
        }

        var device: DeviceKeys {
            get throws { try keys.deviceKeys() }
        }

        var securityEvents: [RoamingSecurityEvent.Kind] {
            audit.notes.compactMap { if case .roamingSecurity(let event) = $0 { event.kind } else { nil } }
        }

        func add(_ fake: FakeS3, recoveryKey: Data? = nil, name: String = "home") async throws -> RoamingStoreAdded {
            let location = try RoamingStoreLocation(
                endpoint: fake.endpoint, region: "us-east-1", bucket: fake.bucket, prefix: RoamingTests.prefix,
                pathStyle: true)
            let reply = try await roaming.roaming(
                .addStore(
                    RoamingStoreAddition(name: name, location: location, accessKeyID: "AKIDEXAMPLE"), secret: "secret",
                    recoveryKey: recoveryKey))
            guard case .storeAdded(let added) = reply else { throw Unexpected(reply) }
            return added
        }

        func devices(_ store: String = "home") async throws -> RoamingDevices {
            let reply = try await roaming.roaming(.devices(store: store))
            guard case .devices(let devices) = reply, let only = devices.first else { throw Unexpected(reply) }
            return only
        }

        // With the fingerprint `other` shows, unless the test gives what the person typed.
        func approve(_ other: Mac, fingerprint: String? = nil) async throws -> RoamingRosterChange {
            let confirmed = try fingerprint ?? RoamingMac(other.device, approvedBy: nil).fingerprint().hex
            let reply = try await roaming.roaming(
                .approve(device: other.device.deviceID.hexText, store: "home", fingerprint: confirmed))
            guard case .rosterChanged(let change) = reply else { throw Unexpected(reply) }
            return change
        }

        func remove(_ other: Mac) async throws -> RoamingRosterChange {
            let reply = try await roaming.roaming(.removeDevice(device: other.device.deviceID.hexText, store: "home"))
            guard case .rosterChanged(let change) = reply else { throw Unexpected(reply) }
            return change
        }

        func join(recoveryKey: Data? = nil) async throws -> RoamingJoin {
            let reply = try await roaming.roaming(.join(store: "home", recoveryKey: recoveryKey))
            guard case .join(let join) = reply else { throw Unexpected(reply) }
            return join
        }
    }

    struct Unexpected: Error {
        let reply: RoamingReply
        init(_ reply: RoamingReply) { self.reply = reply }
    }

    static func key(_ relative: String) -> String {
        prefix + "/" + relative
    }

    // The same JSON with other whitespace and member order, as a store, or someone with its credential, may give it.
    static func reserialized(_ data: Data) throws -> Data {
        try JSONSerialization.data(withJSONObject: JSONSerialization.jsonObject(with: data), options: [.prettyPrinted])
    }

    // A store made by `first`, with its recovery key.
    @discardableResult
    static func made(_ fake: FakeS3, by first: Mac, secret: Data = RecoveryKey.makeSecret()) async throws -> Data {
        guard case .needsRecoveryKey = try await first.add(fake) else { throw Unexpected(.done) }
        guard case .created = try await first.add(fake, recoveryKey: secret) else { throw Unexpected(.done) }
        return secret
    }

    // `second` in the store, approved by `first`.
    static func joined(_ second: Mac, _ fake: FakeS3, approvedBy first: Mac) async throws {
        _ = try await second.add(fake)
        _ = try await second.join()
        _ = try await first.approve(second)
        _ = try await second.devices()
    }

    static func chain(_ fake: FakeS3) throws -> RosterChain {
        var rosters: [Data] = []
        while let data = fake.object(at: key(RoamingObjectKey.roster(UInt64(rosters.count + 1)))) {
            rosters.append(data)
        }
        return try RosterChain(bytes: rosters)
    }

    // A key protector of a machine of the store, sealed for the store's newest roster by `mac`.
    static func protector(_ fake: FakeS3, by mac: Mac, epoch: UInt64 = 1) throws -> (roamingID: String, key: Data) {
        let roster = try chain(fake).newest
        let roamingID = RoamingIDs.make()
        let key = MachineKey.make()
        let sealed = try RoamingKeyProtector.seal(
            key, roamingID: roamingID, epoch: epoch, began: roster.number, for: roster,
            signedBy: RoamingSigner(mac.device))
        fake.put(sealed.bytes, at: Self.key(RoamingObjectKey.keyProtector(roamingID, epoch: epoch)))
        return (roamingID, key)
    }

    // MARK: - The probe and the store

    @Test func makesAStoreOnlyWithARecoveryKeyThePersonSaw() async throws {
        let fake = FakeS3()
        let mac = Mac("Studio")
        guard case .needsRecoveryKey(let summary) = try await mac.add(fake) else { throw Unexpected(.done) }
        #expect(summary.tier.kind == .probeOnly && !summary.joined)
        #expect(mac.records.all.isEmpty && mac.credentials.stores.isEmpty)
        #expect(fake.keys.isEmpty, "the probe leaves nothing")
        let secret = RecoveryKey.makeSecret()
        guard case .created(let created) = try await mac.add(fake, recoveryKey: secret) else {
            throw Unexpected(.done)
        }
        #expect(created.joined && created.roster == 1)
        #expect(fake.keys == [Self.key("rosters/1.json"), Self.key("store.json")])
        let chain = try Self.chain(fake)
        #expect(created.fingerprint == chain.fingerprint)
        #expect(chain.newest.recovery == RecoveryRecipient(try #require(RecoveryKey(secret))))
        #expect(chain.newest.macs.map(\.device) == [try mac.device.deviceID.hexText])
        #expect(mac.credentials.stores == ["home"])
        let writes = fake.requests.filter { $0.method == "PUT" && !$0.path.contains("/probe/") }
        #expect(writes.allSatisfy { $0.headers["if-none-match"] == "*" })
    }

    @Test func aStoreThatIgnoresConditionsIsRefusedAndKeptNowhere() async throws {
        let fake = FakeS3()
        fake.takeConditions(.ignored)
        let mac = Mac("Studio")
        await #expect(
            throws: ServiceError.roaming(
                .storeLacksConditionalWrites(
                    store: "home", reason: "a second create of one key landed"))
        ) {
            try await mac.add(fake)
        }
        #expect(fake.keys.isEmpty && mac.credentials.stores.isEmpty)
    }

    @Test func aStoreThatDoesntImplementTheHeaderIsRefused() async throws {
        let fake = FakeS3()
        fake.takeConditions(.refused(501))
        let error = await #expect(throws: ServiceError.self) { try await Mac("Studio").add(fake) }
        guard case .roaming(.storeLacksConditionalWrites(_, let reason))? = error else {
            Issue.record("\(String(describing: error))")
            return
        }
        #expect(reason.contains("501"))
    }

    @Test func aPublicBucketIsRefused() async throws {
        let fake = FakeS3()
        fake.makePublic()
        await #expect(throws: ServiceError.roaming(.storeIsPublic(store: "home"))) { try await Mac("Studio").add(fake) }
        #expect(fake.keys.isEmpty)
    }

    // The refusal is by the provider's host, so the test names it; FakeS3's session keeps every request in the process.
    @Test func anEndpointThatIgnoresConditionsIsRefusedBeforeAnyRequest() async throws {
        let mac = Mac("Studio")
        let location = try RoamingStoreLocation(
            endpoint: try #require(URL(string: "https://nyc3.digitaloceanspaces.com")), region: "nyc3", bucket: "b")
        await #expect(
            throws: ServiceError.roaming(
                .storeRefused(
                    store: "home", status: nil, code: "",
                    reason: "DigitalOcean Spaces doesn't check the conditions of a write"))
        ) {
            try await mac.roaming.roaming(
                .addStore(
                    RoamingStoreAddition(name: "home", location: location, accessKeyID: "AKID"), secret: "s",
                    recoveryKey: nil))
        }
    }

    @Test func addingAndJoiningNeedProButRemovingNever() async throws {
        let fake = FakeS3()
        let mac = Mac("Studio")
        _ = try await Self.made(fake, by: mac)
        mac.edition.set(.free(.account))
        await #expect(throws: ServiceError.self) { try await mac.add(FakeS3(), name: "other") }
        await #expect(throws: ServiceError.self) {
            try await mac.roaming.roaming(.approve(device: RoamingIDs.make(), store: "home", fingerprint: ""))
        }
        _ = try await mac.roaming.roaming(.removeStore("home"))
        #expect(mac.records.all.isEmpty && mac.credentials.stores.isEmpty)
    }

    // A conditional write answered with a status the client doesn't expect runs the probe again first.
    @Test func anUnexpectedAnswerToAConditionalWriteProbesTheStoreAgain() async throws {
        let fake = FakeS3()
        let first = Mac("Studio")
        _ = try await Self.made(fake, by: first)
        let second = Mac("Laptop")
        _ = try await second.add(fake)
        let request = Self.key(RoamingObjectKey.request(try second.device.deviceID.hexText))
        fake.failNext([.status(400)], method: "PUT", at: request)
        await #expect(throws: ServiceError.self) { try await second.join() }
        #expect(second.records.all.first?.needsProbe == true)
        let probes = fake.requests.count { $0.path.contains("/probe/") }
        _ = try await second.join()
        #expect(fake.requests.count { $0.path.contains("/probe/") } > probes)
        #expect(second.records.all.first?.needsProbe == false)
    }

    // MARK: - Joining

    @Test func aMacJoinsOnceAnotherApprovesItsRequest() async throws {
        let fake = FakeS3()
        let first = Mac("Studio")
        _ = try await Self.made(fake, by: first)
        let protector = try Self.protector(fake, by: first)
        let second = Mac("Laptop")
        guard case .existing(let existing) = try await second.add(fake) else { throw Unexpected(.done) }
        let seenFirst = try await first.devices()
        #expect(!existing.joined && existing.fingerprint == seenFirst.fingerprint)
        guard case .requested(_, let thisMac, let storeFingerprint) = try await second.join() else {
            throw Unexpected(.done)
        }
        #expect(storeFingerprint == existing.fingerprint)
        #expect(thisMac.fingerprint.short.count == 19 && thisMac.name == "Laptop")
        await #expect(throws: ServiceError.roaming(.deviceNotApproved(store: "home"))) {
            try await second.approve(first)
        }
        let seen = try await first.devices()
        #expect(seen.requests == [thisMac])
        #expect(seen.macs.map(\.name) == ["Studio"])
        let change = try await first.approve(second, fingerprint: thisMac.fingerprint.short)
        #expect(change.roster == 2 && change.resealing == RecoveryKeyResealing(resealed: 1, notResealed: []))
        #expect(fake.object(at: Self.key(RoamingObjectKey.request(try second.device.deviceID.hexText))) == nil)
        let both = try await second.devices()
        #expect(both.macs.map(\.name) == ["Studio", "Laptop"] && both.requests.isEmpty)
        let approver = try first.device.deviceID.hexText
        #expect(both.macs.last?.approvedBy == approver)
        let resealed = try RoamingKeyProtector(
            json: #require(fake.object(at: Self.key(RoamingObjectKey.keyProtector(protector.roamingID, epoch: 1)))))
        #expect(resealed.roster == 2 && resealed.began == 1)
        let keys = try second.device
        #expect(try resealed.key(kid: keys.recipient.kid, key: keys.agreementKey) == protector.key)
    }

    // Another request of Laptop's reads its approval before the answer to its own request comes.
    @Test func aRequestAnsweredMeanwhileIsNoLongerAsked() async throws {
        let fake = FakeS3()
        let (first, second) = (Mac("Studio"), Mac("Laptop"))
        _ = try await Self.made(fake, by: first)
        try await Self.joined(second, fake, approvedBy: first)
        let approved = try #require(second.records.all.first)
        let me = try second.device.deviceID.hexText
        var before = approved
        before.rosters.removeLast()
        try second.records.save([before], device: me)
        let two = try #require(fake.object(at: Self.key("rosters/2.json")))
        fake.delete(at: Self.key("rosters/2.json"))
        fake.before("PUT", at: Self.key(RoamingObjectKey.request(me))) {
            fake.put(two, at: Self.key("rosters/2.json"))
            try? second.records.save([approved], device: me)
        }

        _ = try await second.join()

        #expect(second.records.all == [approved] && !approved.requested)
    }

    @Test func aMacWithTheRecoveryKeyJoinsAlone() async throws {
        let fake = FakeS3()
        let first = Mac("Studio")
        let secret = try await Self.made(fake, by: first)
        let protector = try Self.protector(fake, by: first)
        let second = Mac("Laptop")
        _ = try await second.add(fake)
        await #expect(throws: ServiceError.roaming(.recoveryKeyInvalid(store: "home"))) {
            try await second.join(recoveryKey: RecoveryKey.makeSecret())
        }
        guard case .joined(let change) = try await second.join(recoveryKey: secret) else { throw Unexpected(.done) }
        #expect(change.roster == 2 && change.resealing.resealed == 1)
        let roster = try Self.chain(fake).newest
        #expect(roster.signers == [RecoveryRecipient(try #require(RecoveryKey(secret))).signerKID])
        #expect(roster.mac(try second.device.deviceID.hexText)?.approvedBy == nil)
        let sealed = try RoamingKeyProtector(
            json: #require(fake.object(at: Self.key(RoamingObjectKey.keyProtector(protector.roamingID, epoch: 1)))))
        let signer = try second.device.deviceID.hexText
        #expect(sealed.signer == signer)
        #expect(try await first.devices().macs.map(\.name) == ["Studio", "Laptop"])
    }

    @Test func aNewRecoveryKeySignsTheRosterAndReachesEveryKeyProtector() async throws {
        let fake = FakeS3()
        let first = Mac("Studio")
        _ = try await Self.made(fake, by: first)
        let protector = try Self.protector(fake, by: first)
        let replacing = RecoveryKey.makeSecret()
        let reply = try await first.roaming.roaming(.replaceRecoveryKey(store: "home", recoveryKey: replacing))
        guard case .rosterChanged(let change) = reply else { throw Unexpected(reply) }
        #expect(change.resealing.resealed == 1)
        let recovery = try #require(RecoveryKey(replacing))
        let roster = try Self.chain(fake).newest
        #expect(roster.recovery == RecoveryRecipient(recovery))
        #expect(Set(roster.signers) == [try first.device.signerKID, RecoveryRecipient(recovery).signerKID])
        let sealed = try RoamingKeyProtector(
            json: #require(fake.object(at: Self.key(RoamingObjectKey.keyProtector(protector.roamingID, epoch: 1)))))
        #expect(try sealed.key(kid: RecoveryRecipient(recovery).kid, key: recovery.agreementKey) == protector.key)
    }

    // MARK: - A Mac with no recovery key of its own

    @Test func aMacWithNoKeyOfItsOwnTakesTheKeyItMadeItsStoreWith() async throws {
        let fake = FakeS3()
        let mac = Mac("Studio")

        let secret = try await Self.made(fake, by: mac)

        let recipient = RecoveryRecipient(try #require(RecoveryKey(secret)))
        #expect(try mac.keys.storeRecoveryRecipient() == StoreRecoveryRecipient(store: "home", recipient: recipient))
        #expect(mac.library.storeRecoveries == [recipient] && mac.settings.storeRecoveryOffer == nil)
    }

    @Test func aMacWithItsOwnKeyKeepsIt() async throws {
        let fake = FakeS3()
        let mac = Mac("Studio")
        try mac.keys.setRecoveryRecipient(RecoveryRecipient(try #require(RecoveryKey(RecoveryKey.makeSecret()))))

        _ = try await Self.made(fake, by: mac)

        #expect(try mac.keys.storeRecoveryRecipient() == nil && mac.library.storeRecoveries.isEmpty)
        await #expect(throws: ServiceError.self) {
            try await mac.roaming.roaming(.useRecoveryKey(store: "home", roster: nil))
        }
    }

    @Test func aMacTakesTheKeyItJoinedWith() async throws {
        let fake = FakeS3()
        let first = Mac("Studio")
        let secret = try await Self.made(fake, by: first)
        let second = Mac("Laptop")
        _ = try await second.add(fake)

        _ = try await second.join(recoveryKey: secret)

        let recipient = RecoveryRecipient(try #require(RecoveryKey(secret)))
        #expect(try second.keys.storeRecoveryRecipient()?.recipient == recipient)
        #expect(second.settings.storeRecoveryOffer == nil)
    }

    // An offer the person put off stays off while the store's rosters name the same key, and comes back for another.
    @Test func aStoresKeyThePersonPutOffIsOfferedAgainOnlyForAnotherKey() async throws {
        let fake = FakeS3()
        let first = Mac("Studio")
        let second = Mac("Laptop")
        let third = Mac("Mini")
        _ = try await Self.made(fake, by: first)
        try await Self.joined(second, fake, approvedBy: first)

        _ = try await second.roaming.roaming(.dismissRecoveryOffer(store: "home", roster: 1))
        #expect(second.settings.storeRecoveryOffer?.isDismissed == false, "only the offer shown")
        _ = try await second.roaming.roaming(.dismissRecoveryOffer(store: "home", roster: 2))
        let putOff = KeptStoreRecoveryOffer(StoreRecoveryOffer(store: "home", roster: 2), isDismissed: true)
        #expect(second.settings.storeRecoveryOffer == putOff)

        try await Self.joined(third, fake, approvedBy: first)
        _ = try await second.devices()
        #expect(second.settings.storeRecoveryOffer?.isDismissed == true, "roster 3 names the same key")

        _ = try await first.roaming.roaming(.replaceRecoveryKey(store: "home", recoveryKey: RecoveryKey.makeSecret()))
        _ = try await second.devices()
        #expect(
            second.settings.storeRecoveryOffer == KeptStoreRecoveryOffer(StoreRecoveryOffer(store: "home", roster: 4)))
    }

    // Each store as this Mac keeps it, without a request to the store, one this Mac only asked to join included.
    @Test func theStoresAreListedFromWhatThisMacKeeps() async throws {
        let fake = FakeS3()
        let first = Mac("Studio")
        let second = Mac("Laptop")
        _ = try await Self.made(fake, by: first)
        _ = try await second.add(fake)
        _ = try await second.join()
        let requests = fake.requests.count

        let reply = try await second.roaming.roaming(.stores)

        guard case .stores(let stores) = reply, let only = stores.first, stores.count == 1 else {
            throw Unexpected(reply)
        }
        #expect(fake.requests.count == requests)
        #expect(only.name == "home" && only.requested && !only.joined)
        #expect(only.fingerprint == (try Self.chain(fake)).fingerprint)
        let devices = try await second.roaming.roaming(.devices(store: nil))
        guard case .devices = devices else { throw Unexpected(devices) }
    }

    // Another Mac's choice waits for the person, the Mac that chose it takes it at once.
    @Test func aKeyAnotherMacChoseWaitsForThePerson() async throws {
        let fake = FakeS3()
        let first = Mac("Studio")
        let second = Mac("Laptop")
        let secret = try await Self.made(fake, by: first)

        try await Self.joined(second, fake, approvedBy: first)

        #expect(
            second.settings.storeRecoveryOffer == KeptStoreRecoveryOffer(StoreRecoveryOffer(store: "home", roster: 2)))
        #expect(try second.keys.storeRecoveryRecipient() == nil && second.library.storeRecoveries.isEmpty)

        let reply = try await second.roaming.roaming(.useRecoveryKey(store: "home", roster: 2))

        guard case .rosterChanged(let change) = reply else { throw Unexpected(reply) }
        let recipient = RecoveryRecipient(try #require(RecoveryKey(secret)))
        #expect(change.roster == 2)
        #expect(try second.keys.storeRecoveryRecipient()?.recipient == recipient)
        #expect(second.library.storeRecoveries == [recipient] && second.settings.storeRecoveryOffer == nil)

        let replacing = RecoveryKey.makeSecret()
        _ = try await first.roaming.roaming(.replaceRecoveryKey(store: "home", recoveryKey: replacing))
        _ = try await second.devices()

        let replaced = RecoveryRecipient(try #require(RecoveryKey(replacing)))
        #expect(first.library.storeRecoveries.last == replaced && first.settings.storeRecoveryOffer == nil)
        #expect(
            second.settings.storeRecoveryOffer == KeptStoreRecoveryOffer(StoreRecoveryOffer(store: "home", roster: 3)))
        #expect(try second.keys.storeRecoveryRecipient()?.recipient == recipient)
        let stale = ServiceError.invalidInput("home's roster 3 names another recovery key than roster 2 did.")
        await #expect(throws: stale) {
            try await second.roaming.roaming(.useRecoveryKey(store: "home", roster: 2))
        }
        #expect(try second.keys.storeRecoveryRecipient()?.recipient == recipient, "the key the person saw, or none")
        _ = try await second.roaming.roaming(.useRecoveryKey(store: "home", roster: 3))
        #expect(try second.keys.storeRecoveryRecipient()?.recipient == replaced)
    }

    // MARK: - Races

    // Two Macs that approve at once: the second finds roster 2 taken, reads it, and signs roster 3 from it.
    @Test func twoApprovalsAtOnceBothLand() async throws {
        let fake = FakeS3()
        let first = Mac("Studio")
        _ = try await Self.made(fake, by: first)
        let second = Mac("Laptop")
        try await Self.joined(second, fake, approvedBy: first)
        let third = Mac("Mini")
        let fourth = Mac("Air")
        for mac in [third, fourth] {
            _ = try await mac.add(fake)
            _ = try await mac.join()
        }
        async let one = first.approve(third)
        async let two = second.approve(fourth)
        let rosters = try await [one.roster, two.roster].sorted()
        #expect(rosters == [3, 4])
        let newest = try Self.chain(fake).newest
        #expect(newest.macs.count == 4)
    }

    // 409 on every attempt leaves the create unresolved; the next change finds nothing landed and makes it.
    @Test func aRosterCreateThatConflictsOnEveryAttemptLeavesTheChangeUnresolved() async throws {
        let fake = FakeS3()
        let first = Mac("Studio")
        _ = try await Self.made(fake, by: first)
        let second = Mac("Laptop")
        _ = try await second.add(fake)
        _ = try await second.join()
        fake.failNext(Array(repeating: .status(409), count: 4), method: "PUT", at: Self.key("rosters/2.json"))
        await #expect(
            throws: ServiceError.roaming(
                .storeUnavailable(store: "home", reason: "writes to one object kept conflicting"))
        ) {
            try await first.approve(second)
        }
        #expect(fake.object(at: Self.key("rosters/2.json")) == nil)
        #expect(try await first.approve(second).roster == 2)
    }

    // A create whose answer was lost finds its own bytes when it is sent again, whether the store applied it at once
    // or just before the second attempt.
    @Test(arguments: [FakeS3.Failure.lostAnswer(committed: true), .lostAnswerCommittingLater])
    func aRosterWhoseAnswerWasLostIsFoundByItsBytes(_ failure: FakeS3.Failure) async throws {
        let fake = FakeS3()
        let first = Mac("Studio")
        _ = try await Self.made(fake, by: first)
        let second = Mac("Laptop")
        _ = try await second.add(fake)
        _ = try await second.join()
        fake.failNext([failure], method: "PUT", at: Self.key("rosters/2.json"))
        #expect(try await first.approve(second).roster == 2)
        let chain = try Self.chain(fake)
        #expect(chain.newest.number == 2 && chain.newest.macs.count == 2)
    }

    // 412 and 404 to a key protector's If-Match: it is read again and sealed again, or found gone.
    @Test func aKeyProtectorThatChangedOrWentDuringItsResealIsReadAgain() async throws {
        let fake = FakeS3()
        let first = Mac("Studio")
        _ = try await Self.made(fake, by: first)
        let changed = try Self.protector(fake, by: first)
        let gone = try Self.protector(fake, by: first)
        let second = Mac("Laptop")
        _ = try await second.add(fake)
        _ = try await second.join()
        let changedKey = Self.key(RoamingObjectKey.keyProtector(changed.roamingID, epoch: 1))
        let goneKey = Self.key(RoamingObjectKey.keyProtector(gone.roamingID, epoch: 1))
        let replacement = MachineKey.make()
        let other = try RoamingKeyProtector.seal(
            replacement, roamingID: changed.roamingID, epoch: 1, began: 1, for: Self.chain(fake).newest,
            signedBy: RoamingSigner(first.device))
        fake.interfere(before: "PUT", at: changedKey, .put(other.bytes))
        fake.interfere(before: "PUT", at: goneKey, .delete)
        let change = try await first.approve(second)
        #expect(change.resealing == RecoveryKeyResealing(resealed: 1, notResealed: []))
        #expect(fake.object(at: goneKey) == nil)
        let resealed = try RoamingKeyProtector(json: #require(fake.object(at: changedKey)))
        let keys = try second.device
        let opened = try resealed.key(kid: keys.recipient.kid, key: keys.agreementKey)
        #expect(resealed.roster == 2 && opened == replacement)
        let puts = fake.requests.filter { $0.method == "PUT" && $0.path.hasSuffix("/keys/1.json") }
        #expect(puts.allSatisfy { $0.headers["if-match"] != nil })
    }

    // MARK: - Rosters someone else changed

    @Test func aDeletedNewestRosterIsARollbackThatAChangePutsBack() async throws {
        let fake = FakeS3()
        let first = Mac("Studio")
        _ = try await Self.made(fake, by: first)
        let second = Mac("Laptop")
        try await Self.joined(second, fake, approvedBy: first)
        let rosterTwo = try #require(fake.object(at: Self.key("rosters/2.json")))
        fake.delete(at: Self.key("rosters/2.json"))
        let listed = try await second.devices()
        #expect(listed.problem == ServiceError.roaming(.rosterRollback(store: "home", held: 2)).explanation)
        #expect(listed.roster == 2)
        #expect(second.securityEvents == [.rosterRollback])
        let third = Mac("Mini")
        _ = try await third.add(fake)
        _ = try await third.join()
        let change = try await second.approve(third)
        #expect(change.roster == 3)
        #expect(fake.object(at: Self.key("rosters/2.json")) == rosterTwo)
        #expect(second.securityEvents.suffix(2) == [.rosterRollback, .rostersRestored])
    }

    @Test func aForgedRosterIsReportedThenDeletedByTheNextChange() async throws {
        let fake = FakeS3()
        let first = Mac("Studio")
        _ = try await Self.made(fake, by: first)
        let outsider = try Roster.sign(
            Roster.Content(
                store: try Self.chain(fake).newest.store, number: 2, previous: try Self.chain(fake).newest.sha256,
                recovery: RecoveryRecipient(try #require(RecoveryKey(RecoveryKey.makeSecret()))), macs: [], names: [:]),
            by: [P256.Signing.PrivateKey()])
        fake.put(outsider.bytes, at: Self.key("rosters/2.json"))
        let listed = try await first.devices()
        #expect(listed.problem?.description.contains("Roster 2 of home") == true)
        #expect(first.securityEvents == [.rosterUnverified])
        let second = Mac("Laptop")
        _ = try await second.add(fake)
        _ = try await second.join()
        let change = try await first.approve(second)
        #expect(change.roster == 2)
        #expect(try Self.chain(fake).newest.mac(try second.device.deviceID.hexText) != nil)
        #expect(first.securityEvents.contains(.rosterDeleted))
    }

    @Test func aForgedRosterServedAgainIsRecordedOnce() async throws {
        let fake = FakeS3()
        let first = Mac("Studio")
        _ = try await Self.made(fake, by: first)
        let one = try Self.chain(fake).newest
        let outsider = try Roster.sign(
            Roster.Content(
                store: one.store, number: 2, previous: one.sha256,
                recovery: RecoveryRecipient(try #require(RecoveryKey(RecoveryKey.makeSecret()))), macs: [], names: [:]),
            by: [P256.Signing.PrivateKey()])
        fake.put(outsider.bytes, at: Self.key("rosters/2.json"))
        _ = try await first.devices()
        fake.put(try Self.reserialized(outsider.bytes), at: Self.key("rosters/2.json"))

        _ = try await first.devices()

        #expect(first.securityEvents == [.rosterUnverified])
    }

    // A roster that doesn't verify is deleted only while it reads the same: another Mac's created since stays.
    @Test func aRosterAnotherMacCreatedSinceTheReadStays() async throws {
        let fake = FakeS3()
        let first = Mac("Studio")
        _ = try await Self.made(fake, by: first)
        let second = Mac("Laptop")
        try await Self.joined(second, fake, approvedBy: first)
        let third = Mac("Mini")
        _ = try await third.add(fake)
        _ = try await third.join()
        let two = try Self.chain(fake).newest
        let theirs = try Roster.sign(
            Roster.Content(
                store: two.store, number: 3, previous: two.sha256, recovery: two.recovery, macs: two.macs, names: [:]),
            by: [try second.device.signingKey])
        let three = Self.key("rosters/3.json")
        fake.put(Data("{}".utf8), at: three)
        fake.before("GET", at: three) {
            fake.before("GET", at: three) { fake.put(theirs.bytes, at: three) }
        }

        #expect(try await first.approve(third).roster == 4)

        #expect(fake.object(at: three) == theirs.bytes)
        #expect(!first.securityEvents.contains(.rosterDeleted))
    }

    @Test func aRollbackIsRecordedOnceHoweverOftenTheMacsAreListed() async throws {
        let fake = FakeS3()
        let first = Mac("Studio")
        _ = try await Self.made(fake, by: first)
        let second = Mac("Laptop")
        try await Self.joined(second, fake, approvedBy: first)
        let rosterTwo = try #require(fake.object(at: Self.key("rosters/2.json")))
        fake.delete(at: Self.key("rosters/2.json"))
        for _ in 1...3 {
            _ = try await second.devices()
        }
        #expect(second.securityEvents == [.rosterRollback])
        fake.put(rosterTwo, at: Self.key("rosters/2.json"))
        #expect(try await second.devices().problem == nil)
        fake.delete(at: Self.key("rosters/2.json"))
        _ = try await second.devices()
        #expect(second.securityEvents == [.rosterRollback, .rosterRollback], "a rollback after the store came back")
    }

    @Test func aStoreThatCantBeReadIsListedAsThisMacVerifiedIt() async throws {
        let home = FakeS3()
        let work = FakeS3(bucket: "work")
        let mac = Mac("Studio")
        _ = try await Self.made(home, by: mac)
        guard case .needsRecoveryKey = try await mac.add(work, name: "work") else { throw Unexpected(.done) }
        guard case .created = try await mac.add(work, recoveryKey: RecoveryKey.makeSecret(), name: "work") else {
            throw Unexpected(.done)
        }
        work.failNext(Array(repeating: .status(503), count: 4))
        let reply = try await mac.roaming.roaming(.devices(store: nil))
        guard case .devices(let listed) = reply else { throw Unexpected(reply) }
        #expect(listed.map(\.store) == ["home", "work"])
        #expect(listed[0].problem == nil && listed[0].macs.count == 1)
        #expect(listed[1].macs.map(\.name) == ["Studio"] && listed[1].roster == 1)
        #expect(listed[1].problem?.kind == .temporary)
    }

    // Roster 2 of a later format, signed by `key`: roster 1's successor with `format` 2 and `changes` on top.
    static func newerRoster(_ fake: FakeS3, by key: any JOSESigningKey, _ changes: [String: Any] = [:]) throws -> Data {
        let newest = try chain(fake).newest
        let current = try Roster.sign(
            Roster.Content(
                store: newest.store, number: 2, previous: newest.sha256, recovery: newest.recovery, macs: newest.macs,
                names: [:]),
            by: [P256.Signing.PrivateKey()])
        let unverified = try JWS.General(json: current.bytes).unverifiedPayload()
        var payload = try #require(JSONSerialization.jsonObject(with: unverified) as? [String: Any])
        payload["format"] = 2
        payload.merge(changes) { $1 }
        return try JWS.General.sign(JSONSerialization.data(withJSONObject: payload), by: [key]).encoded()
    }

    // A later format that no Mac of the store signed is anyone's: unverified, and gone at the next change.
    @Test func aRosterOfANewerFormatThatNoMacSignedIsDeletedByTheNextChange() async throws {
        let fake = FakeS3()
        let first = Mac("Studio")
        _ = try await Self.made(fake, by: first)
        fake.put(try Self.newerRoster(fake, by: P256.Signing.PrivateKey()), at: Self.key("rosters/2.json"))
        let second = Mac("Laptop")
        _ = try await second.add(fake)
        _ = try await second.join()

        #expect(try await first.devices().problem?.description.contains("Roster 2 of home") == true)
        #expect(first.securityEvents == [.rosterUnverified])
        #expect(try await first.approve(second).roster == 2)
        #expect(first.securityEvents.contains(.rosterDeleted))
    }

    // A newer build's roster, which a Mac of the store signed, stays, and changes wait for an update; its payload is
    // read for its format before anything else.
    @Test func aRosterOfANewerFormatThatAMacSignedStaysAndStopsEveryChange() async throws {
        let fake = FakeS3()
        let first = Mac("Studio")
        _ = try await Self.made(fake, by: first)
        let newer = try Self.newerRoster(fake, by: first.device.signingKey, ["macs": "kept another way"])
        fake.put(newer, at: Self.key("rosters/2.json"))
        let second = Mac("Laptop")
        _ = try await second.add(fake)
        _ = try await second.join()

        await #expect(throws: ServiceError.roaming(.rosterTooNew(store: "home", number: 2))) {
            try await first.approve(second)
        }
        #expect(fake.object(at: Self.key("rosters/2.json")) == newer && first.securityEvents.isEmpty)
    }

    // Rosters serialized again, their payloads and signatures as they were, are the ones each Mac verified: no fork, no
    // event, and one fingerprint for the store (ADR-0260 point 7).
    @Test func aRosterSerializedAgainIsTheRosterEachMacVerified() async throws {
        let fake = FakeS3()
        let first = Mac("Studio")
        _ = try await Self.made(fake, by: first)
        let second = Mac("Laptop")
        try await Self.joined(second, fake, approvedBy: first)
        for number: UInt64 in [1, 2] {
            let key = Self.key(RoamingObjectKey.roster(number))
            fake.put(try Self.reserialized(#require(fake.object(at: key))), at: key)
        }
        let third = Mac("Mini")
        guard case .existing(let existing) = try await third.add(fake) else { throw Unexpected(.done) }
        _ = try await third.join()

        #expect(try await second.devices().problem == nil)
        #expect(try await first.approve(third).roster == 3)
        #expect(existing.fingerprint == (try await first.devices().fingerprint))
        #expect(first.securityEvents.isEmpty && second.securityEvents.isEmpty)
    }

    // Roster 2 deleted and another put in its place that a Mac of roster 1 signed: a fork, which no Mac resolves alone.
    @Test func aReplacedRosterIsAForkThatStopsEveryChange() async throws {
        let fake = FakeS3()
        let first = Mac("Studio")
        _ = try await Self.made(fake, by: first)
        let second = Mac("Laptop")
        try await Self.joined(second, fake, approvedBy: first)
        let one = try RosterChain(bytes: [try #require(fake.object(at: Self.key("rosters/1.json")))]).newest
        let fork = try Roster.sign(
            Roster.Content(
                store: one.store, number: 2, previous: one.sha256, recovery: one.recovery, macs: one.macs, names: [:]),
            by: [try first.device.signingKey])
        fake.put(fork.bytes, at: Self.key("rosters/2.json"))
        let listed = try await second.devices()
        #expect(listed.problem == ServiceError.roaming(.rosterReplaced(store: "home", number: 2)).explanation)
        #expect(second.securityEvents == [.rosterReplaced])
        let third = Mac("Mini")
        _ = try await third.add(fake)
        await #expect(throws: ServiceError.roaming(.rosterReplaced(store: "home", number: 2))) {
            try await second.approve(third)
        }
        #expect(fake.object(at: Self.key("rosters/2.json")) == fork.bytes, "nothing after it is deleted")
    }

    // A roster gone from the middle of the chain is a deletion, never its end: a Mac behind it changes nothing, and the
    // next change on a Mac that holds it puts it back (ADR-0260 point 7).
    @Test func aRosterDeletedInTheMiddleStopsTheMacsBehindItUntilAMacThatHoldsItPutsItBack() async throws {
        let fake = FakeS3()
        let first = Mac("Studio")
        _ = try await Self.made(fake, by: first)
        let second = Mac("Laptop")
        try await Self.joined(second, fake, approvedBy: first)
        for name in ["Mini", "Pro"] {
            let other = Mac(name)
            _ = try await other.add(fake)
            _ = try await other.join()
            _ = try await first.approve(other)
        }
        let fifth = Mac("Air")
        _ = try await fifth.add(fake)
        _ = try await fifth.join()
        let three = try #require(fake.object(at: Self.key("rosters/3.json")))
        fake.delete(at: Self.key("rosters/3.json"))

        let listed = try await second.devices()

        let missing = ServiceError.roaming(.rosterMissing(store: "home", number: 3))
        #expect(listed.problem == missing.explanation)
        #expect(listed.roster == 2)
        await #expect(throws: missing) { try await second.approve(fifth) }
        #expect(fake.object(at: Self.key("rosters/3.json")) == nil, "the Mac behind it makes no roster 3 of its own")
        #expect(try await first.approve(fifth).roster == 5)
        #expect(fake.object(at: Self.key("rosters/3.json")) == three)
        #expect(first.securityEvents.contains(.rostersRestored))
        let after = try await second.devices()
        #expect(after.problem == nil && after.roster == 5)
    }

    // Bytes at a roster number past the next that no Mac or recovery key of the chain signed are no deletion: a
    // listing goes on without them, and the next change deletes them (ADR-0260 point 7).
    @Test func bytesPastTheNextRosterThatNoMacSignedStopNoChange() async throws {
        let fake = FakeS3()
        let first = Mac("Studio")
        _ = try await Self.made(fake, by: first)
        let second = Mac("Laptop")
        try await Self.joined(second, fake, approvedBy: first)
        let junk = Self.key("rosters/4.json")
        fake.put(Data("{}".utf8), at: junk)
        let third = Mac("Mini")
        _ = try await third.add(fake)
        _ = try await third.join()

        #expect(try await second.devices().problem == nil)
        #expect(try await second.approve(third).roster == 3)

        #expect(fake.object(at: junk) == nil)
        #expect(second.securityEvents.last == .rosterDeleted)
    }

    // A Mac removed earlier and a replaced recovery key sign no roster after the newest: one of theirs listed past the
    // next is no deletion, and the next change deletes it (ADR-0260 point 7).
    @Test func aLaterRosterOfARemovedMacOrAnOldRecoveryKeyStopsNoChange() async throws {
        let fake = FakeS3()
        let first = Mac("Studio")
        let secret = try await Self.made(fake, by: first)
        let second = Mac("Laptop")
        try await Self.joined(second, fake, approvedBy: first)
        _ = try await first.remove(second)
        _ = try await first.roaming.roaming(
            .replaceRecoveryKey(store: "home", recoveryKey: RecoveryKey.makeSecret()))
        let newest = try Self.chain(fake).newest
        let old = try #require(RecoveryKey(secret))
        let planted: [(Int, any JOSESigningKey)] = [(6, try second.device.signingKey), (7, old.signingKey)]
        for (number, key) in planted {
            let later = try Roster.sign(
                Roster.Content(
                    store: newest.store, number: UInt64(number), previous: newest.sha256, recovery: newest.recovery,
                    macs: newest.macs, names: [:]),
                by: [key])
            fake.put(later.bytes, at: Self.key("rosters/\(number).json"))
        }
        let third = Mac("Mini")
        _ = try await third.add(fake)
        _ = try await third.join()

        #expect(try await first.devices().problem == nil)
        #expect(try await first.approve(third).roster == 5)

        #expect(fake.object(at: Self.key("rosters/6.json")) == nil)
        #expect(fake.object(at: Self.key("rosters/7.json")) == nil)
    }

    // A roster another Mac created between this Mac's read and its listing is read again, not taken for a deletion
    // (ADR-0260 point 7).
    @Test func aRosterCreatedBetweenTheReadAndTheListingIsReadAgain() async throws {
        let fake = FakeS3()
        let first = Mac("Studio")
        _ = try await Self.made(fake, by: first)
        let second = Mac("Laptop")
        try await Self.joined(second, fake, approvedBy: first)
        let third = Mac("Mini")
        _ = try await third.add(fake)
        _ = try await third.join()
        _ = try await first.approve(third)
        let key = Self.key("rosters/3.json")
        let three = try #require(fake.object(at: key))
        fake.delete(at: key)
        fake.before("GET", at: "") { fake.put(three, at: key) }

        let listed = try await second.devices()

        #expect(listed.problem == nil && listed.roster == 3)
        #expect(second.securityEvents.isEmpty)
    }

    // A replaced roster with the next one after it, which doesn't follow this Mac's: a listing finds the fork too, so
    // the machines stop (ADR-0260 point 7).
    @Test func aReplacedRosterWinsOverTheNextOneThatDoesntFollow() async throws {
        let fake = FakeS3()
        let first = Mac("Studio")
        _ = try await Self.made(fake, by: first)
        let second = Mac("Laptop")
        try await Self.joined(second, fake, approvedBy: first)
        let one = try #require(try Self.chain(fake).roster(1))
        let fork = try Roster.sign(
            Roster.Content(
                store: one.store, number: 2, previous: one.sha256, recovery: one.recovery, macs: one.macs, names: [:]),
            by: [try first.device.signingKey])
        fake.put(fork.bytes, at: Self.key("rosters/2.json"))
        let next = try Roster.sign(
            Roster.Content(
                store: one.store, number: 3, previous: fork.sha256, recovery: one.recovery, macs: one.macs, names: [:]),
            by: [try first.device.signingKey])
        fake.put(next.bytes, at: Self.key("rosters/3.json"))

        let listed = try await second.devices()

        #expect(listed.problem == ServiceError.roaming(.rosterReplaced(store: "home", number: 2)).explanation)
    }

    // A replaced roster with a later one listed is a fork, not a deletion, so it stops the machines too (ADR-0260
    // point 7).
    @Test func aReplacedRosterWinsOverALaterOneListed() async throws {
        let fake = FakeS3()
        let first = Mac("Studio")
        _ = try await Self.made(fake, by: first)
        let second = Mac("Laptop")
        try await Self.joined(second, fake, approvedBy: first)
        let one = try #require(try Self.chain(fake).roster(1))
        let fork = try Roster.sign(
            Roster.Content(
                store: one.store, number: 2, previous: one.sha256, recovery: one.recovery, macs: one.macs, names: [:]),
            by: [try first.device.signingKey])
        fake.put(fork.bytes, at: Self.key("rosters/2.json"))
        let later = try Roster.sign(
            Roster.Content(
                store: one.store, number: 4, previous: fork.sha256, recovery: one.recovery, macs: one.macs, names: [:]),
            by: [try first.device.signingKey])
        fake.put(later.bytes, at: Self.key("rosters/4.json"))

        let listed = try await second.devices()

        #expect(listed.problem == ServiceError.roaming(.rosterReplaced(store: "home", number: 2)).explanation)
    }

    // A roster deleted from the middle: a Mac behind it takes the one after for junk, deletes it and signs its own in
    // the deleted one's place. A Mac that held both finds its own replaced, and puts back nothing of its chain over
    // the other's (ADR-0260 point 7).
    @Test func aMacWhoseRostersAnotherChainTookFindsItsOwnReplaced() async throws {
        let fake = FakeS3()
        let first = Mac("Studio")
        _ = try await Self.made(fake, by: first)
        let behind = Mac("Laptop")
        try await Self.joined(behind, fake, approvedBy: first)
        let third = Mac("Mini")
        try await Self.joined(third, fake, approvedBy: first)
        let fourth = Mac("Pro")
        try await Self.joined(fourth, fake, approvedBy: third)
        #expect(try await first.devices().roster == 4)
        fake.delete(at: Self.key("rosters/3.json"))
        let fifth = Mac("Air")
        _ = try await fifth.add(fake)
        _ = try await fifth.join()

        #expect(try await behind.approve(fifth).roster == 3)
        #expect(fake.object(at: Self.key("rosters/4.json")) == nil, "the Mac behind took it for junk")

        let replaced = ServiceError.roaming(.rosterReplaced(store: "home", number: 3))
        #expect(try await first.devices().problem == replaced.explanation)
        await #expect(throws: replaced) { try await first.remove(fourth) }
        #expect(fake.object(at: Self.key("rosters/4.json")) == nil, "nothing of the held chain is put back")
        #expect(first.securityEvents.contains(.rosterReplaced))
    }

    // A removed Mac signs a roster over its removal while this Mac's next one is still there, and a Mac behind takes
    // it, deleting this Mac's next one as junk and signing its own: a slot that doesn't follow is read past, down to
    // the replaced one (ADR-0260 point 7).
    @Test func aRosterReplacedBelowOneThatDoesntFollowIsFound() async throws {
        let fake = FakeS3()
        let first = Mac("Studio")
        _ = try await Self.made(fake, by: first)
        let removed = Mac("Laptop")
        try await Self.joined(removed, fake, approvedBy: first)
        let behind = Mac("Mini")
        try await Self.joined(behind, fake, approvedBy: first)
        let three = try Self.chain(fake).newest
        _ = try await first.remove(removed)
        try await Self.joined(Mac("Pro"), fake, approvedBy: first)
        let over = try Roster.sign(
            Roster.Content(
                store: three.store, number: 4, previous: three.sha256, recovery: three.recovery, macs: three.macs,
                names: [:]),
            by: [try removed.device.signingKey])
        fake.put(over.bytes, at: Self.key("rosters/4.json"))
        #expect(try await behind.remove(removed).roster == 5)
        let five = try #require(fake.object(at: Self.key("rosters/5.json")))

        let replaced = ServiceError.roaming(.rosterReplaced(store: "home", number: 4))
        #expect(try await first.devices().problem == replaced.explanation)
        await #expect(throws: replaced) { try await first.remove(behind) }

        #expect(fake.object(at: Self.key("rosters/5.json")) == five, "the other chain's roster stays")
        #expect(fake.object(at: Self.key("rosters/4.json")) == over.bytes)
    }

    // A change puts back the newest roster this Mac holds while a Mac behind it signs another in that slot: the slot
    // read again is `rosterReplaced`, and nothing goes on from this Mac's own (ADR-0260 point 7).
    @Test func aRestoreThatMeetsAnotherMacsRosterFindsItsOwnReplaced() async throws {
        let fake = FakeS3()
        let first = Mac("Studio")
        _ = try await Self.made(fake, by: first)
        let behind = Mac("Laptop")
        try await Self.joined(behind, fake, approvedBy: first)
        try await Self.joined(Mac("Mini"), fake, approvedBy: first)
        let two = try #require(try Self.chain(fake).roster(2))
        let key = Self.key("rosters/3.json")
        fake.delete(at: key)
        let other = try Roster.sign(
            Roster.Content(
                store: two.store, number: 3, previous: two.sha256, recovery: two.recovery,
                macs: two.macs + [RoamingMac(try Mac("Air").device, approvedBy: try behind.device.deviceID.hexText)],
                names: [:]),
            by: [try behind.device.signingKey])
        fake.before("PUT", at: key) { fake.put(other.bytes, at: key) }

        await #expect(throws: ServiceError.roaming(.rosterReplaced(store: "home", number: 3))) {
            try await first.remove(behind)
        }

        #expect(fake.object(at: key) == other.bytes)
        #expect(fake.object(at: Self.key("rosters/4.json")) == nil, "nothing goes on from this Mac's roster 3")
        #expect(first.securityEvents.contains(.rosterReplaced))
    }

    // A removed Mac whose access key still works signs a roster in place of its removal. A plain join takes nothing
    // after it; the store's recovery key takes rosters only when their newest names it, and never ones that let the
    // removed Mac back in (ADR-0260 point 7).
    @Test func aRemovedMacsRosterInPlaceOfItsRemovalIsNeverJoined() async throws {
        let fake = FakeS3()
        let first = Mac("Studio")
        let secret = try await Self.made(fake, by: first)
        let second = Mac("Laptop")
        try await Self.joined(second, fake, approvedBy: first)
        let two = try Self.chain(fake).newest
        _ = try await first.remove(second)
        let held = try #require(fake.object(at: Self.key("rosters/3.json")))
        let keepsIt = try Roster.sign(
            Roster.Content(
                store: two.store, number: 3, previous: two.sha256, recovery: two.recovery, macs: two.macs, names: [:]),
            by: [try second.device.signingKey])
        fake.put(keepsIt.bytes, at: Self.key("rosters/3.json"))
        let replaced = ServiceError.roaming(.rosterReplaced(store: "home", number: 3))
        #expect(try await first.devices().problem == replaced.explanation)

        await #expect(throws: replaced) { try await first.join() }
        await #expect(throws: ServiceError.roaming(.rosterReadmits(store: "home", number: 3))) {
            try await first.join(recoveryKey: secret)
        }
        let other = RecoveryKey(RecoveryKey.makeSecret())
        let ownKey = try Roster.sign(
            Roster.Content(
                store: two.store, number: 3, previous: two.sha256, recovery: RecoveryRecipient(try #require(other)),
                macs: two.macs, names: [:]),
            by: [try second.device.signingKey, try #require(other).signingKey])
        fake.put(ownKey.bytes, at: Self.key("rosters/3.json"))
        await #expect(throws: ServiceError.roaming(.recoveryKeyInvalid(store: "home"))) {
            try await first.join(recoveryKey: secret)
        }

        #expect(first.records.all.first?.rosters.last == held, "this Mac keeps the rosters it verified")
        #expect(try await first.devices().problem == replaced.explanation)
    }

    // Mini, a Mac of the store still, signs a name that nearly fills its roster. Carried on, it would leave no room for
    // the one that removes Mini.
    @Test func aRosterCarriesNoNameLongerThanAMacGives() async throws {
        let (a, b, c) = (Mac("Studio"), Mac("Air"), Mac("Mini"))
        let fake = try await RoamingMachineTests.store(a, b, c)
        let newest = try Self.chain(fake).newest
        let keys = try c.device
        var names = try newest.names(kid: keys.recipient.kid, key: keys.agreementKey)
        names[try b.me] = String(repeating: "a", count: 50_000)
        let filled = try Roster.sign(
            Roster.Content(
                store: newest.store, number: 4, previous: newest.sha256, recovery: newest.recovery, macs: newest.macs,
                names: names),
            by: [keys.signingKey])
        fake.put(filled.bytes, at: Self.key(RoamingObjectKey.roster(4)))

        #expect(try await a.remove(c).roster == 5)

        #expect(try Self.chain(fake).newest.bytes.count < 20_000)
        let seen = try await b.devices()
        #expect(seen.roster == 5)
        #expect(seen.macs.map(\.device) == [try a.me, try b.me])
    }

    // A removed Mac comes back under a new device ID through a Mac of the store that someone with its credential
    // controls: with its old keys, which that Mac approves, or with new ones the removed Mac approves. The store's
    // recovery key takes no chain whose newest roster names a key of a Mac this Mac removed there, or a Mac that one
    // approved (ADR-0260 point 7).
    @Test func aRemovedMacUnderANewDeviceIDIsNeverJoined() async throws {
        let fake = FakeS3()
        let first = Mac("Studio")
        let secret = try await Self.made(fake, by: first)
        let second = Mac("Laptop")
        try await Self.joined(second, fake, approvedBy: first)
        let accomplice = Mac("Mini")
        try await Self.joined(accomplice, fake, approvedBy: first)
        let three = try Self.chain(fake).newest
        _ = try await first.remove(second)
        let held = try #require(fake.object(at: Self.key("rosters/4.json")))
        let removed = try #require(three.mac(try second.device.deviceID.hexText))
        let stays = three.macs.filter { $0.device != removed.device }
        let sameKeys = RoamingMac(
            device: RoamingIDs.make(), keyKind: removed.keyKind, agreementKey: removed.agreementKey,
            signingKey: removed.signingKey, approvedBy: try accomplice.device.deviceID.hexText)
        let newKeys = RoamingMac(try Mac("Spare").device, approvedBy: removed.device)
        let comebacks: [(RoamingMac, [any JOSESigningKey])] = [
            (sameKeys, [try accomplice.device.signingKey]),
            (newKeys, [try accomplice.device.signingKey, try second.device.signingKey]),
        ]

        for (comeback, signers) in comebacks {
            let back = try Roster.sign(
                Roster.Content(
                    store: three.store, number: 4, previous: three.sha256, recovery: three.recovery,
                    macs: stays + [comeback], names: [:], removed: RoamingRemoval(device: removed.device, machines: [])),
                by: signers)
            fake.put(back.bytes, at: Self.key("rosters/4.json"))

            await #expect(throws: ServiceError.roaming(.rosterReadmits(store: "home", number: 4))) {
                try await first.join(recoveryKey: secret)
            }
        }
        #expect(first.records.all.first?.rosters.last == held, "this Mac keeps the rosters it verified")
    }

    // A Mac behind a removal signs a replacement that still names the removed Mac. Once the person removes it there,
    // as `rosterReplaced` says, the join with the recovery key takes the chain, whose older rosters still name it
    // (ADR-0260 point 7).
    @Test func aJoinTakesAReplacementOnceThePersonRemovesTheMacItKept() async throws {
        let fake = FakeS3()
        let first = Mac("Studio")
        let secret = try await Self.made(fake, by: first)
        let behind = Mac("Laptop")
        try await Self.joined(behind, fake, approvedBy: first)
        let removed = Mac("Mini")
        try await Self.joined(removed, fake, approvedBy: first)
        _ = try await behind.devices()
        _ = try await first.remove(removed)
        fake.delete(at: Self.key("rosters/4.json"))
        let added = Mac("Air")
        _ = try await added.add(fake)
        _ = try await added.join()
        #expect(try await behind.approve(added).roster == 4)
        let replaced = ServiceError.roaming(.rosterReplaced(store: "home", number: 4))
        #expect(try await first.devices().problem == replaced.explanation)
        await #expect(throws: ServiceError.roaming(.rosterReadmits(store: "home", number: 4))) {
            try await first.join(recoveryKey: secret)
        }

        #expect(try await behind.remove(removed).roster == 5)

        guard case .joined(let joined) = try await first.join(recoveryKey: secret) else { throw Unexpected(.done) }
        #expect(joined.roster == 5)
        #expect(try await first.devices().problem == nil)
    }

    // A store whose access key stopped working takes a new one, once it passes the probe and opens the store this Mac
    // pinned; a key that opens another store is refused, and the old one stays (ADR-0260 point 5).
    @Test func aStoreTakesANewAccessKeyOnlyForItself() async throws {
        let fake = FakeS3()
        let first = Mac("Studio")
        _ = try await Self.made(fake, by: first)
        let replace = RoamingRequest.replaceCredential(store: "home", accessKeyID: "AKIDNEW", secret: "new secret")

        guard case .store(let store) = try await first.roaming.roaming(replace) else { throw Unexpected(.done) }

        #expect(store.name == "home")
        #expect(
            try first.credentials.credential(store: "home")
                == RoamingCredential(accessKeyID: "AKIDNEW", secret: "new secret"))
        // What another request saves while the probe runs stays.
        let records = first.records
        let device = try first.device.deviceID.hexText
        fake.before("GET", at: Self.key(RoamingObjectKey.store)) {
            var stores = (try? records.stores(device: device)) ?? []
            stores[0].noted.insert("saved meanwhile")
            try? records.save(stores, device: device)
        }
        _ = try await first.roaming.roaming(.replaceCredential(store: "home", accessKeyID: "AKIDNEWER", secret: "s"))
        #expect(first.records.all.first?.noted.contains("saved meanwhile") == true)
        let another = FakeS3()
        _ = try await Self.made(another, by: Mac("Laptop"))
        for key in another.keys {
            fake.put(try #require(another.object(at: key)), at: key)
        }
        let elsewhere = RoamingRequest.replaceCredential(store: "home", accessKeyID: "AKIDOTHER", secret: "other")
        await #expect(
            throws: ServiceError.roaming(
                .storeRefused(store: "home", status: nil, code: "", reason: "that access key opens another store"))
        ) { try await first.roaming.roaming(elsewhere) }
        #expect(try first.credentials.credential(store: "home")?.accessKeyID == "AKIDNEWER")
        await #expect(throws: ServiceError.roaming(.unknownStore("work"))) {
            try await first.roaming.roaming(.replaceCredential(store: "work", accessKeyID: "AKID", secret: "s"))
        }
    }

    // MARK: - Approving

    // A request replaced between the listing the person read and the approve names other keys under the same device
    // ID: the approve refuses it, and no roster names them (ADR-0260 point 7).
    @Test func anApproveRefusesARequestReplacedSinceThePersonSawIt() async throws {
        let fake = FakeS3()
        let first = Mac("Studio")
        _ = try await Self.made(fake, by: first)
        let second = Mac("Laptop")
        _ = try await second.add(fake)
        _ = try await second.join()
        let shown = try #require(try await first.devices().requests.first?.fingerprint)
        let device = try second.device.deviceID
        let forged = try RoamingJoinRequest.make(
            DeviceKeys(
                deviceID: device, kind: .software, agreementKey: P256.KeyAgreement.PrivateKey(),
                signingKey: P256.Signing.PrivateKey()),
            name: "Laptop", roster: Self.chain(fake).newest)
        fake.put(forged.bytes, at: Self.key(RoamingObjectKey.request(device.hexText)))

        await #expect(throws: ServiceError.self) { try await first.approve(second, fingerprint: shown.short) }

        #expect(try Self.chain(fake).newest.number == 1)
        #expect(fake.object(at: Self.key(RoamingObjectKey.request(device.hexText))) == forged.bytes)
    }

    // An approve whose roster landed but whose reseal didn't end reseals when it runs again (ADR-0260 point 7).
    @Test func anApproveRunAgainAfterItsRosterLandedReseals() async throws {
        let fake = FakeS3()
        let first = Mac("Studio")
        _ = try await Self.made(fake, by: first)
        let protector = try Self.protector(fake, by: first)
        let second = Mac("Laptop")
        _ = try await second.add(fake)
        _ = try await second.join()
        let key = Self.key(RoamingObjectKey.keyProtector(protector.roamingID, epoch: 1))
        fake.failNext(Array(repeating: .status(503), count: 4), method: "PUT", at: key)
        await #expect(throws: ServiceError.self) { try await first.approve(second) }
        #expect(try Self.chain(fake).newest.number == 2)

        let again = try await first.approve(second)

        #expect(again.roster == 2 && again.resealing == RecoveryKeyResealing(resealed: 1, notResealed: []))
        let keys = try second.device
        let resealed = try RoamingKeyProtector(json: #require(fake.object(at: key)))
        #expect(try resealed.key(kid: keys.recipient.kid, key: keys.agreementKey) == protector.key)
    }

    // A name longer than a roster keeps is cut by its UTF-8 bytes, on a character's edge, and reaches the roster.
    @Test func aLongMacNameIsCutToWhatARosterKeeps() async throws {
        let fake = FakeS3()
        let first = Mac("Studio")
        _ = try await Self.made(fake, by: first)
        let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{200D}\u{1F466}"
        let second = Mac(String(repeating: family, count: 40))
        try await Self.joined(second, fake, approvedBy: first)

        #expect(try await first.devices().macs.last?.name == String(repeating: family, count: 5))
    }

    // MARK: - Removing a Mac

    @Test func aRemovedMacChangesNothingAndItsKeyProtectorsStayAsTheRemovalRecordsThem() async throws {
        let fake = FakeS3()
        let first = Mac("Studio")
        _ = try await Self.made(fake, by: first)
        let second = Mac("Laptop")
        try await Self.joined(second, fake, approvedBy: first)
        let signed = try Self.protector(fake, by: second)
        let change = try await first.remove(second)
        #expect(change.roster == 3)
        let chain = try Self.chain(fake)
        let removal = try #require(chain.newest.removed)
        let removed = try second.device.deviceID.hexText
        #expect(removal.device == removed)
        let sealed = try RoamingKeyProtector(
            json: #require(fake.object(at: Self.key(RoamingObjectKey.keyProtector(signed.roamingID, epoch: 1)))))
        #expect(
            removal.machines == [RoamingRemoval.Machine(roamingID: signed.roamingID, keyProtectors: [sealed.sha256])])
        try sealed.accept(in: chain, at: signed.roamingID, epoch: 1)
        let late = try RoamingKeyProtector.seal(
            MachineKey.make(), roamingID: signed.roamingID, epoch: 2, began: 2, for: try #require(chain.roster(2)),
            signedBy: RoamingSigner(try second.device))
        #expect(throws: JOSE.Problem.badSignature) { try late.accept(in: chain, at: signed.roamingID, epoch: 2) }
        let third = Mac("Mini")
        _ = try await third.add(fake)
        _ = try await third.join()
        await #expect(throws: ServiceError.roaming(.deviceNotApproved(store: "home"))) {
            try await second.approve(third)
        }
        #expect(try await second.devices().macs.map(\.name) == [nil])
    }
}
