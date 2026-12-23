import CryptoKit
import Foundation
import OSMatesDomain
import OSMatesExpectations
import OSMatesTesting
import Synchronization
import Testing

@testable import OSMatesApplication

// The remote API's pairing and requests as osmatesd decides on them (docs/remote-protocol.md sections 2 to 8, 13).
@Suite(.timeLimit(.minutes(1))) struct DeviceAccessTests {
    final class Time: Sendable {
        private let value = Mutex(Date(timeIntervalSince1970: 1_800_000_000))
        var now: Date { value.withLock { $0 } }
        func pass(_ seconds: TimeInterval) { value.withLock { $0 += seconds } }
    }

    static let key = "0123456789abcdef"
    static let confirming = P256.Signing.PrivateKey()

    let time = Time()
    let store = FakePairedDeviceStore()
    let keys = FakeMacRemoteKeyStore()
    let audit = FakeAuditRecorder()
    let access: DeviceAccess
    let mac = DeviceTLSKey(P256.Signing.PrivateKey().publicKey)
    let phone = DevicePairingDesk.Caller(
        key: DeviceTLSKey(P256.Signing.PrivateKey().publicKey), address: "192.168.1.30")

    init() {
        access = DeviceAccess(
            store: store, keys: keys, audit: audit, surroundings: .studio, timing: .init(poll: .milliseconds(2)),
            now: { [time] in time.now })
    }

    static func deviceKeys(confirmation: P256.Signing.PublicKey? = confirming.publicKey) -> PairedDeviceKeys {
        PairedDeviceKeys(
            answer: JWK(P256.Signing.PrivateKey().publicKey), sealing: JWK(P256.KeyAgreement.PrivateKey().publicKey),
            confirmation: confirmation.map { JWK($0) })
    }

    func serve() async throws {
        _ = try await access.answer(.serving(DeviceListenerReport(key: mac, port: 7341)))
    }

    func pair(_ keys: PairedDeviceKeys = deviceKeys(), kind: PairedDevice.Kind = .iPhone) async throws {
        let asked = DevicePairingRequest(
            method: .scan, secret: try await openCode(), name: "Phone", kind: kind, keys: keys)
        guard case .pairing(let pairing, nil) = try await access.answer(.startPairing(asked, by: phone)) else {
            Issue.record("no pairing")
            return
        }
        _ = try await access.answerDevicePairing(pairing.id, allow: true)
    }

    // The secret as the code holds it.
    func openCode() async throws -> Data {
        let link = try #require(try await access.openDeviceWindow(.scan).window?.link)
        let items = URLComponents(string: link.text)?.queryItems
        return try #require(items?.first { $0.name == "s" }?.value.flatMap { Base64URL.decode($0) })
    }

    func request(
        _ operation: String = "createMachine", target: String = "/v1/machines", body: String = "a",
        machine: String? = nil, key: String? = nil, needsConfirmation: Bool = false, isAudited: Bool = true,
        signature: DeviceSignature? = nil
    ) -> DeviceRequest {
        DeviceRequest(
            device: phone.key.id, address: phone.address, operation: operation, method: "POST", target: target,
            bodyDigest: Data(SHA256.hash(data: Data(body.utf8))), machine: machine,
            needsConfirmation: needsConfirmation, key: key, isAudited: isAudited, signature: signature)
    }

    func begin(_ request: DeviceRequest) async throws -> DeviceAdmission {
        guard case .admission(let admission) = try await access.answer(.begin(request)) else {
            throw ServiceError.invalidInput("no admission")
        }
        return admission
    }

    func run(_ request: DeviceRequest) async throws -> UUID {
        guard case .run(let id) = try await begin(request) else { throw ServiceError.invalidInput("not run") }
        return id
    }

    var ops: [String] { audit.calls.map(\.call.op) }

    // MARK: - Pairing

    @Test func nothingIsServedWithoutTheListener() async throws {
        #expect(try await access.listenerState() == DeviceListenerState())
        #expect(try await access.pairedDevicesStatus(after: nil, waiting: .zero).isServed == false)
        await #expect(throws: ServiceError.self) { _ = try await access.openDeviceWindow(.scan) }
        #expect(try await access.answer(.mac(nil)) == .refused(.turnedOff))
        try await serve()
        #expect(try await access.listenerState().macID == keys.keys.macID)
        await access.stopped()
        #expect(try await access.listenerState().macID == nil)
    }

    @Test func thePersonsYesPairsTheDevice() async throws {
        try await serve()
        let asked = DevicePairingRequest(
            method: .scan, secret: try await openCode(), name: "Phone", kind: .iPhone, keys: Self.deviceKeys())
        let started = try await access.answer(.startPairing(asked, by: phone))
        guard case .pairing(let pairing, nil) = started else {
            Issue.record("\(started)")
            return
        }
        let question = try #require(try await access.pairedDevicesStatus(after: nil, waiting: .zero).question)
        #expect(question.name == "Phone" && question.address == phone.address && question.digits?.count == 6)
        #expect(try await access.listenerState().pairing?.fingerprint == phone.key.fingerprint)

        async let waited = access.answer(.pairing(pairing.id, by: phone.key, wait: .seconds(30)))
        let answer = try await access.answerDevicePairing(question.id, allow: true)
        #expect(answer.isAllowed && answer.device.id == phone.key.id)
        guard case .pairing(let ended, let paired?) = try await waited else {
            Issue.record("the device wasn't told")
            return
        }
        #expect(ended.state == .allowed && paired.macID == keys.keys.macID && paired.macName == "Studio")
        #expect(paired.signingKey.thumbprint == keys.keys.macID && paired.device.device == store.book.devices.first)
        #expect(try await access.listenerState().devices.map(\.id) == [phone.key.id])
        // The audit's line names the device and its keys, and no secret of the pairing.
        let line = try #require(audit.calls.first?.call)
        #expect(line.op == "startPairing" && line.mustBeWritten)
        #expect(line.detail["keys"] == .array(asked.keys.thumbprints.map { AuditValue($0) }))
        #expect(!"\(audit.entries)".contains(Base64URL.encode(try #require(asked.secret))))
    }

    @Test func thePersonsNoKeepsNothing() async throws {
        try await serve()
        let asked = DevicePairingRequest(
            method: .scan, secret: try await openCode(), name: "Phone", kind: .iPhone, keys: Self.deviceKeys())
        guard case .pairing(let pairing, _) = try await access.answer(.startPairing(asked, by: phone)) else { return }
        _ = try await access.answerDevicePairing(pairing.id, allow: false)
        guard case .pairing(let ended, nil) = try await access.answer(.pairing(pairing.id, by: phone.key, wait: .zero))
        else {
            Issue.record("the device wasn't told")
            return
        }
        #expect(ended.state == .refused && store.book.devices.isEmpty)
        await #expect(throws: ServiceError.self) { _ = try await access.answerDevicePairing(pairing.id, allow: true) }
    }

    // A pairing nobody could write down doesn't reach the person.
    @Test func aPairingNeedsTheTrail() async throws {
        try await serve()
        let secret = try await openCode()
        audit.refuseAgents("the disk is full")
        let asked = DevicePairingRequest(
            method: .scan, secret: secret, name: "Phone", kind: .iPhone, keys: Self.deviceKeys())
        #expect(try await access.answer(.startPairing(asked, by: phone)) == .refused(.auditUnavailable))
        #expect(try await access.pairedDevicesStatus(after: nil, waiting: .zero).question == nil)
    }

    @Test func aDeviceThatCannotBeKeptIsNotPaired() async throws {
        try await serve()
        let asked = DevicePairingRequest(
            method: .scan, secret: try await openCode(), name: "Phone", kind: .iPhone, keys: Self.deviceKeys())
        guard case .pairing(let pairing, _) = try await access.answer(.startPairing(asked, by: phone)) else { return }
        store.failWrites(with: ServiceError.storageFailed("full"))
        await #expect(throws: ServiceError.self) { _ = try await access.answerDevicePairing(pairing.id, allow: true) }
        store.failWrites(with: nil)
        _ = try await access.answerDevicePairing(pairing.id, allow: true)
        #expect(store.book.devices.count == 1, "the person can answer once more")
    }

    @Test func newKeysTakeTheOldOnesPlace() async throws {
        try await serve()
        try await pair()
        let before = try #require(store.book.devices.first)
        let keys = Self.deviceKeys()
        let asked = DevicePairingRequest(method: .again, name: "Another", kind: .iPad, keys: keys)
        guard case .pairing(let pairing, _) = try await access.answer(.startPairing(asked, by: phone)) else { return }
        let question = try #require(try await access.pairedDevicesStatus(after: nil, waiting: .zero).question)
        #expect(question.name == "Phone" && question.kind == .iPhone && question.digits == nil)
        _ = try await access.answerDevicePairing(pairing.id, allow: true)
        let after = try #require(store.book.devices.first)
        #expect(after.keys == keys && after.id == before.id && after.name == "Phone")
    }

    @Test func aRemovedDeviceIsKnownAsOne() async throws {
        try await serve()
        try await pair()
        _ = try await run(request(key: Self.key))
        let gone = try await access.removePairedDevice(phone.key.id)
        #expect(gone.name == "Phone" && store.attempts.isEmpty)
        let state = try await access.listenerState()
        #expect(state.devices.isEmpty && state.removed == [phone.key.fingerprint])
        #expect(try await begin(request()) == .refused(.notPaired))
        try await pair()
        #expect(try await access.listenerState().removed.isEmpty)
    }

    // MARK: - What a device changes about itself

    func watch(_ key: DeviceTLSKey = DeviceTLSKey(P256.Signing.PrivateKey().publicKey), confirms: Bool = false)
        -> DeviceWatchRequest
    {
        DeviceWatchRequest(
            name: "Watch", model: "Watch7,5", tlsKey: key,
            keys: Self.deviceKeys(confirmation: confirms ? Self.confirming.publicKey : nil))
    }

    func addWatch(_ asked: DeviceWatchRequest) async throws -> DeviceReply {
        let run = try await confirmed(request("addWatch", target: "/v1/devices/self/watches"))
        return try await access.answer(.change(.addWatch(asked), run: run))
    }

    @Test func aWatchComesAndGoesWithItsIPhone() async throws {
        try await serve()
        try await pair()
        #expect(try await addWatch(watch(confirms: true)) == .refused(.unreadable), "a Watch confirms nothing")
        let asked = watch()
        guard case .device(let added) = try await addWatch(asked) else {
            Issue.record("no Watch")
            return
        }
        #expect(added.device.owner == phone.key.id && added.device.id == asked.tlsKey.id)
        let run = try await self.run(request("removeWatch"))
        #expect(try await access.answer(.change(.removeWatch(asked.tlsKey.id), run: run)) == .done)
        #expect(store.book.devices.map(\.id) == [phone.key.id])
        _ = try await addWatch(asked)
        _ = try await access.removePairedDevice(phone.key.id)
        #expect(store.book.devices.isEmpty && store.book.removed.count == 2)
    }

    // Whatever the helper says, a new device comes with the person's word alone.
    @Test func aWatchNeedsAConfirmedRequestOfItsOwn() async throws {
        try await serve()
        try await pair()
        func adding(_ run: UUID) async throws -> DeviceReply {
            try await access.answer(.change(.addWatch(watch()), run: run))
        }
        #expect(try await adding(UUID()) == .refused(.notAdmitted))
        #expect(try await adding(try await run(request("addWatch"))) == .refused(.notAdmitted), "not confirmed")
        let other = try await confirmed(request("deleteMachine"))
        #expect(try await adding(other) == .refused(.notAdmitted), "confirmed for something else")
        let run = try await confirmed(request("addWatch"))
        guard case .device = try await adding(run) else {
            Issue.record("no Watch")
            return
        }
        #expect(try await adding(run) == .refused(.notAdmitted), "one for each confirmation")
        #expect(store.book.devices.count == 2)
    }

    @Test func aChangeNeedsItsRequestUnderWay() async throws {
        try await serve()
        try await pair()
        #expect(try await access.answer(.change(.remove, run: UUID())) == .refused(.notAdmitted))
        let rename = try await run(request("updateDevice"))
        #expect(try await access.answer(.change(.remove, run: rename)) == .refused(.notAdmitted))
        guard case .device(let renamed) = try await access.answer(.change(.rename("Work"), run: rename)) else {
            Issue.record("no new name")
            return
        }
        #expect(renamed.device.name == "Work" && store.book.devices.first?.name == "Work")
        let ended = try await run(request("removeDevice"))
        _ = try await access.answer(.end(ended, .answered(status: 204, nil)))
        #expect(try await access.answer(.change(.remove, run: ended)) == .refused(.notAdmitted))
        let removing = try await run(request("removeDevice"))
        #expect(try await access.answer(.change(.remove, run: removing)) == .done)
        #expect(store.book.devices.isEmpty && store.book.removed == [phone.key.fingerprint])
    }

    // The helper can't open a screen on its own word, nor two for one request.
    @Test func aScreenNeedsItsRequestUnderWay() async throws {
        try await serve()
        try await pair()
        let refused = DeviceReply.refused(.notAdmitted)
        #expect(try await access.answer(.screen(machine: "dev", run: UUID())) == refused)
        let other = try await run(request("getMachine", machine: "dev"))
        #expect(try await access.answer(.screen(machine: "dev", run: other)) == refused)
        let opening = try await run(request("openView", machine: "dev"))
        #expect(try await access.answer(.screen(machine: "build-01", run: opening)) == refused)
        guard case .viewer(let viewer) = try await access.answer(.screen(machine: "dev", run: opening)) else {
            Issue.record("no viewer")
            return
        }
        #expect(viewer.id == phone.key.id)
        #expect(try await access.answer(.screen(machine: "dev", run: opening)) == refused)
        let removed = try await run(request("openView", machine: "dev"))
        _ = try await access.removePairedDevice(phone.key.id)
        #expect(try await access.answer(.screen(machine: "dev", run: removed)) == refused)
    }

    // Each of them pinned the old key, so none finishes a handshake to be told anything.
    @Test func aNewKeyOfTheMacForgetsEveryDevice() async throws {
        try await serve()
        try await pair()
        _ = try await addWatch(watch())
        _ = try await run(request(key: Self.key))
        _ = try await access.openDeviceWindow(.scan)
        let gone = try await access.removeAll()
        #expect(gone.map(\.name) == ["Phone", "Watch"])
        #expect(store.book == PairedDeviceBook() && store.attempts.isEmpty)
        #expect(try await access.pairedDevicesStatus(after: nil, waiting: .zero).window == nil)
        store.failWrites(with: ServiceError.storageFailed("full"))
        await #expect(throws: ServiceError.self) { _ = try await access.removeAll() }
    }

    // MARK: - Requests

    @Test func aRequestIsWrittenBeforeItRunsAndItsEndAfter() async throws {
        try await serve()
        try await pair()
        let id = try await run(request())
        #expect(ops == ["startPairing", "createMachine"] && audit.results.count == 1)
        #expect(audit.calls.last?.by == AuditActor(device: try #require(store.book.devices.first).reference))
        _ = try await access.answer(.end(id, .answered(status: 201, nil)))
        #expect(audit.results.count == 2)
        _ = try await access.answer(.end(id, .answered(status: 201, nil)))
        #expect(audit.results.count == 2, "ends once")
        audit.refuseAgents("the disk is full")
        #expect(try await begin(request()) == .refused(.auditUnavailable))
    }

    @Test func theSameRequestGetsTheFirstAnswer() async throws {
        try await serve()
        try await pair()
        let id = try await run(request(key: Self.key, needsConfirmation: false))
        #expect(try await begin(request(key: Self.key)) == .refused(.keyInUse))
        #expect(try await begin(request(body: "b", key: Self.key)) == .refused(.keyReused))
        let answer = DeviceAnswer(status: 201, fields: [], body: Data("{}".utf8))
        _ = try await access.answer(.end(id, .answered(status: 201, answer)))
        // Before the confirmation, which it already had.
        #expect(try await begin(request(key: Self.key, needsConfirmation: true)) == .again(answer))
        #expect(audit.calls.last?.call.detail["repeats"] != nil)
        #expect(try await begin(request(body: "b", key: Self.key)) == .refused(.keyReused))
        time.pass(DeviceAttempt.lifetime)
        _ = try await run(request(body: "b", key: Self.key))
    }

    @Test func aRefusedRequestCanBeTriedAgain() async throws {
        try await serve()
        try await pair()
        let id = try await run(request(key: Self.key))
        _ = try await access.answer(.end(id, .refused(code: "machineRunning")))
        #expect(audit.results.last?.error == "machineRunning")
        _ = try await run(request(key: Self.key))
    }

    // osmatesd or its helper ended in the middle: nobody knows whether it was done, so it isn't done twice.
    @Test func aRequestThatWasCutOffIsNotRunAgain() async throws {
        try await serve()
        try await pair()
        _ = try await run(request(key: Self.key))
        await access.stopped()
        try await serve()
        #expect(try await begin(request(key: Self.key)) == .refused(.outcomeUnknown))
    }

    @Test func aRequestThatCannotBeKeptDoesNotRun() async throws {
        try await serve()
        try await pair()
        store.failWrites(with: ServiceError.storageFailed("full"))
        #expect(try await begin(request(key: Self.key)) == .refused(.notKept))
        store.failWrites(with: nil)
        _ = try await run(request(key: Self.key))
    }

    struct Challenge {
        var nonce: String
        var keyID: String
        var macID: String

        func signed(by key: P256.Signing.PrivateKey = DeviceAccessTests.confirming) throws -> DeviceSignature {
            let base = Data("base \(nonce)".utf8)
            return DeviceSignature(
                nonce: nonce, keyID: keyID, macID: macID, signed: base,
                signature: try key.signature(for: base).rawRepresentation)
        }
    }

    // What osmatesd asks to have signed instead of running the request.
    func challenge(_ request: DeviceRequest) async throws -> Challenge {
        guard case .confirm(let nonce, let keyID, let macID) = try await begin(request) else {
            throw ServiceError.invalidInput("no confirmation asked")
        }
        return Challenge(nonce: nonce, keyID: keyID, macID: macID)
    }

    func confirmed(_ request: DeviceRequest) async throws -> UUID {
        var request = request
        request.needsConfirmation = true
        request.signature = try await challenge(request).signed()
        return try await run(request)
    }

    @Test func aConfirmationIsForItsRequestOnce() async throws {
        try await serve()
        try await pair()
        var request = self.request("deleteMachine", needsConfirmation: true)
        let first = try await challenge(request)
        #expect(first.keyID == JWK(Self.confirming.publicKey).thumbprint && first.macID == keys.keys.macID)
        request.signature = try first.signed()
        _ = try await run(request)
        #expect(audit.calls.last?.call.detail["confirmed"] == AuditValue(true))
        let second = try await challenge(request)
        var other = self.request("deleteMachine", target: "/v1/machines/m2", needsConfirmation: true)
        other.signature = try second.signed()
        _ = try await challenge(other)
    }

    enum Forgery: CaseIterable { case anotherKey, anotherMac, anotherKeysName }

    // Each has the nonce the Mac just gave and a signature that is right for what it signs or says.
    @Test(arguments: Forgery.allCases) func aConfirmationNamesThisMacAndTheDevicesKey(_ forgery: Forgery) async throws {
        try await serve()
        try await pair()
        var request = self.request("deleteMachine", needsConfirmation: true)
        var challenge = try await self.challenge(request)
        var key = Self.confirming
        switch forgery {
        case .anotherKey: key = P256.Signing.PrivateKey()
        case .anotherMac: challenge.macID = JWK(P256.Signing.PrivateKey().publicKey).thumbprint
        case .anotherKeysName: challenge.keyID = JWK(P256.Signing.PrivateKey().publicKey).thumbprint
        }
        request.signature = try challenge.signed(by: key)
        let next = try await self.challenge(request)
        #expect(next.nonce != challenge.nonce && audit.results.last?.error == "confirmationRequired")
        request.signature = try next.signed()
        _ = try await run(request)
    }

    // The app offers to pair again once a Mac says that it isn't paired, so a file that can't be read says it not.
    @Test func devicesThatCannotBeReadAreNotRemovedOnes() async throws {
        store.failReads(with: ServiceError.storageFailed("damaged"))
        try await serve()
        await #expect(throws: ServiceError.self) { _ = try await begin(request()) }
        store.failReads(with: nil)
        #expect(try await begin(request()) == .refused(.notPaired))
    }

    @Test func aDeviceWithoutAPasscodeCannotConfirm() async throws {
        try await serve()
        try await pair(Self.deviceKeys(confirmation: nil))
        #expect(try await begin(request(needsConfirmation: true)) == .refused(.confirmationImpossible))
        #expect(audit.results.last?.result == .refused)
    }

    // MARK: - The list

    @Test func theListSaysWhenADeviceWasLastUsedAndWhatItRuns() async throws {
        try await serve()
        try await pair()
        time.pass(100)
        let connection = UUID()
        _ = try await access.answer(.connected(connection, phone.key.id, address: phone.address))
        #expect(store.book.devices.first?.lastUsedAt == time.now)
        _ = try await access.answer(.uses(phone.key.id, appVersion: "1.2", systemVersion: "iOS 27.3"))
        #expect(store.book.devices.first?.appVersion == "1.2")
        time.pass(30)
        _ = try await run(request())
        #expect(store.book.devices.first?.lastUsedAt == time.now - 30, "to the minute")
        _ = try await access.answer(.disconnected(connection))
        let sessions = audit.entries.compactMap { if case .session(_, let opened, _) = $0 { opened } else { nil } }
        #expect(sessions == [true, false])
    }

    @Test func aWaitEndsWithAChange() async throws {
        let status = try await access.pairedDevicesStatus(after: nil, waiting: .zero)
        async let next = access.pairedDevicesStatus(after: status.sequence, waiting: .seconds(30))
        try await serve()
        #expect(try await next.isServed)
    }

    @Test func strangersGetOneLine() async throws {
        _ = try await access.answer(.refusedStrangers(12))
        _ = try await access.answer(.refusedStrangers(0))
        #expect(ops == ["unknownDevices"] && audit.calls.first?.call.detail == ["count": AuditValue(12)])
    }
}
