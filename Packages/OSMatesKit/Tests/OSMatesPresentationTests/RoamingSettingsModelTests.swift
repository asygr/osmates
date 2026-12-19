import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesPresentation
import OSMatesTesting
import Testing

// Settings > Roaming's model: the stores as osmatesd keeps them, each one's Macs or this Mac's request, the fingerprint
// shown sent with an approval, and Add Store's steps with the recovery key shown before it's sent (ADR-0260 point 23).
@MainActor
@Suite struct RoamingSettingsModelTests {
    let service = ScriptedRoamingService()
    let key = DeviceFingerprint(hex: String(repeating: "ab", count: 32))!

    func summary(_ name: String, joined: Bool = true, requested: Bool = false) throws -> RoamingStoreSummary {
        let location = try RoamingStoreLocation(
            endpoint: try #require(URL(string: "https://minio.example.net")), region: "us-east-1", bucket: "vms")
        return RoamingStoreSummary(
            name: name, location: location, fingerprint: key, joined: joined, requested: requested)
    }

    func model() -> RoamingSettingsModel {
        RoamingSettingsModel(service: service) { RoamingServiceStatus(checkpointsAtShutdown: false, stores: 1) }
    }

    @Test func readsEachStoresMacsOrThisMacsRequest() async throws {
        let mac = RoamingDevice(device: "me", name: "Air", fingerprint: key, keyKind: .software)
        let asking = RoamingDevice(device: "new", name: "Studio", fingerprint: key, keyKind: .software)
        service.answer(
            .stores, with: .stores([try summary("home"), try summary("lab", joined: false, requested: true)]))
        service.answer(
            .devices(store: "home"),
            with: .devices([
                RoamingDevices(
                    store: "home", fingerprint: key, roster: 3, thisMac: "me", macs: [mac], requests: [asking])
            ]))
        service.answer(
            .devices(store: "lab"),
            with: .devices([
                RoamingDevices(
                    store: "lab", fingerprint: key, roster: 2, thisMac: "me", macs: [asking], requests: [mac])
            ]))
        let model = model()

        await model.reload()

        #expect(!service.requests.contains { if case .join = $0 { true } else { false } }, "a join needs Pro")
        #expect(model.stores?.map(\.id) == ["home", "lab"])
        #expect(model.store("home")?.devices?.requests == [asking])
        #expect(model.store("lab")?.request?.thisMac == mac && model.store("lab")?.devices == nil)
        #expect(model.checkpointsAtShutdown == false)

        await model.approve(asking, in: "home")
        #expect(service.requests.contains(.approve(device: "new", store: "home", fingerprint: key.hex)))
    }

    // A roster replaced while this Mac waits is the waiting row's problem, which a read without Pro still finds.
    @Test func aStoreThisMacWaitsForKeepsItsProblem() async throws {
        let mac = RoamingDevice(device: "me", name: "Air", fingerprint: key, keyKind: .software)
        let replaced = ServiceError.roaming(.rosterReplaced(store: "lab", number: 3)).explanation
        service.answer(.stores, with: .stores([try summary("lab", joined: false, requested: true)]))
        service.answer(
            .devices(store: "lab"),
            with: .devices([
                RoamingDevices(
                    store: "lab", fingerprint: key, roster: 2, thisMac: "me", macs: [], requests: [mac],
                    problem: replaced)
            ]))
        let model = model()

        await model.reload()

        #expect(model.store("lab")?.waitingProblem == replaced && model.store("lab")?.request?.thisMac == mac)
        #expect(model.store("lab")?.devices == nil)
    }

    @Test func aFailedChangeIsTheAlertsAndAStoreThatDoesntReadKeepsItsProblem() async throws {
        service.answer(.stores, with: .stores([try summary("home")]))
        let offline = ServiceError.roaming(.storeUnavailable(store: "home", reason: "offline"))
        service.fail(.devices(store: "home"), with: offline)
        service.fail(.testStore("home"), with: offline)
        let model = model()

        await model.reload()
        #expect(model.store("home")?.problem != nil)
        await model.test("home")
        #expect(model.failure?.action == .test && model.failure?.store == "home")
    }

    // A test that passes says so, until the next request to a store or the pane closes.
    @Test func aTestThatPassesSaysSo() async throws {
        service.answer(.stores, with: .stores([try summary("home")]))
        let offline = ServiceError.roaming(.storeUnavailable(store: "home", reason: "offline"))
        let model = model()

        await model.test("home")
        #expect(model.passed == "home" && model.failure == nil)
        #expect(await model.send(.replaceCredential(store: "home", accessKeyID: "AKIA", secret: "s3cret")) == nil)
        #expect(model.passed == nil)
        await model.test("home")
        await model.reload()
        #expect(model.passed == nil)
        await model.test("home")
        model.close()
        #expect(model.passed == nil)
        await model.test("home")
        service.fail(.testStore("home"), with: offline)
        await model.test("home")
        #expect(model.passed == nil && model.failure?.action == .test)
    }

    // A store this Mac added without joining offers Ask to Join, and one it asked to join waits for approval.
    @Test func aStoreThisMacHasntJoinedOffersToJoin() async throws {
        service.answer(
            .stores,
            with: .stores([
                try summary("home"), try summary("lab", joined: false),
                try summary("team", joined: false, requested: true),
            ]))
        let model = model()

        await model.reload()

        #expect(model.store("home")?.joining == nil)
        #expect(model.store("lab")?.joining == .notAsked)
        #expect(model.store("team")?.joining == .waiting)
        await model.askToJoin("lab")
        #expect(service.requests.contains(.join(store: "lab", recoveryKey: nil)) && model.failure == nil)

        let offline = ServiceError.roaming(.storeUnavailable(store: "lab", reason: "offline"))
        service.fail(.join(store: "lab", recoveryKey: nil), with: offline)
        await model.askToJoin("lab")
        #expect(model.failure?.action == .askToJoin && model.failure?.store == "lab")
        await model.checkJoin("lab")
        #expect(model.failure?.action == .checkJoin)
    }

    // A key made for an empty store is shown before it's sent, and Try Again sends the same one.
    @Test func addingAnEmptyStoreSendsTheKeyItShowed() async throws {
        let settings = model()
        let store = try summary("home", joined: false)
        let add = AddStoreModel(settings: settings)
        add.name = "home"
        add.endpoint = "https://minio.example.net"
        add.region = "us-east-1"
        add.bucket = "vms"
        add.accessKeyID = "AKIA"
        add.secret = "s3cret"
        let addition = RoamingStoreAddition(name: "home", location: store.location, accessKeyID: "AKIA")
        service.answer(
            .addStore(addition, secret: "s3cret", recoveryKey: nil), with: .storeAdded(.needsRecoveryKey(store)))
        #expect(add.canAdd && add.tier?.kind == .probeOnly)

        await add.add()
        #expect(add.step == .needsRecoveryKey(store))
        add.makeKey()
        let made = try #require(add.made)
        let secret = try #require(RecoveryKey.secret(fromText: made))
        add.makeKey()
        #expect(add.made == made)
        service.answer(.addStore(addition, secret: "s3cret", recoveryKey: secret), with: .storeAdded(.created(store)))

        await add.create()
        #expect(add.step == .created(store))
        add.close()
        #expect(add.secret.isEmpty && add.made == nil)
    }

    // A typed key is sent as its secret; one made here goes unused when another Mac made the store meanwhile.
    @Test func aTypedKeyIsParsedAndAMadeOneCanGoUnused() async throws {
        let settings = model()
        let store = try summary("home", joined: false)
        let add = AddStoreModel(settings: settings)
        add.name = "home"
        add.endpoint = "https://minio.example.net"
        add.region = "us-east-1"
        add.bucket = "vms"
        add.accessKeyID = "AKIA"
        add.secret = "s3cret"
        add.keyChoice = .typed
        add.typedKey = "not a key"
        #expect(add.recoveryKey == nil && !add.canCreate)
        let typed = RecoveryKey.makeSecret()
        add.typedKey = RecoveryKey.text(of: typed)
        #expect(add.recoveryKey == typed)

        add.keyChoice = .new
        add.makeKey()
        let made = try #require(add.recoveryKey)
        let addition = RoamingStoreAddition(name: "home", location: store.location, accessKeyID: "AKIA")
        service.answer(.addStore(addition, secret: "s3cret", recoveryKey: made), with: .storeAdded(.existing(store)))
        await add.create()

        #expect(add.step == .existing(store) && add.madeUnused)
        add.back()
        #expect(add.step == .store && add.problem == nil)
    }

    @Test func aStoreWithMacsAsksToJoin() async throws {
        let settings = model()
        let store = try summary("home", joined: false)
        let add = AddStoreModel(settings: settings)
        add.name = "home"
        add.endpoint = "https://storage.googleapis.com"
        #expect(add.endpointRefusal != nil && !add.canAdd)
        add.endpoint = "https://minio.example.net"
        add.region = "us-east-1"
        add.bucket = "vms"
        add.accessKeyID = "AKIA"
        add.secret = "s3cret"
        let addition = RoamingStoreAddition(name: "home", location: store.location, accessKeyID: "AKIA")
        service.answer(.addStore(addition, secret: "s3cret", recoveryKey: nil), with: .storeAdded(.existing(store)))
        let mac = RoamingDevice(device: "me", name: "Air", fingerprint: key, keyKind: .software)
        service.answer(
            .join(store: "home", recoveryKey: nil),
            with: .join(.requested(store: "home", thisMac: mac, storeFingerprint: key)))

        await add.add()
        await add.askToJoin()

        #expect(add.step == .requested(store, RoamingSettingsModel.JoinRequest(thisMac: mac, storeFingerprint: key)))
    }
}
