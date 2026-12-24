import CryptoKit
import Foundation
import OSMatesDomain
import OSMatesExpectations
import OSMatesTesting
import Testing

@testable import OSMatesApplication
@testable import OSMatesPresentation

// Settings > Remote's iPhones and iPads over osmatesd's own half, with keys in memory.
@MainActor @Suite(.timeLimit(.minutes(1))) struct PairedDevicesModelTests {
    let store = FakePairedDeviceStore()
    let access: DeviceAccess
    let mac = DeviceTLSKey(P256.Signing.PrivateKey().publicKey)
    let phone = DevicePairingDesk.Caller(
        key: DeviceTLSKey(P256.Signing.PrivateKey().publicKey), address: "192.168.1.30")

    init() async throws {
        access = DeviceAccess(
            store: store, keys: FakeMacRemoteKeyStore(), audit: FakeAuditRecorder(), surroundings: .studio,
            timing: DeviceAccess.Timing(poll: .milliseconds(2)))
        _ = try await access.answer(.serving(DeviceListenerReport(key: mac, port: 7341)))
    }

    var isWindowOpen: Bool {
        get async throws { try await access.pairedDevicesStatus(after: nil, waiting: .zero).window != nil }
    }

    // A paired device that asks for new keys.
    func askAgain() async throws {
        let asked = DevicePairingRequest(
            method: .again, name: "Phone", kind: .iPhone,
            keys: PairedDeviceKeys(answer: JWK(P256.Signing.PrivateKey().publicKey)))
        guard case .pairing = try await access.answer(.startPairing(asked, by: phone)) else {
            throw ServiceError.invalidInput("the device can't ask")
        }
    }

    // By the digits, up to the person's question.
    func compare(by caller: DevicePairingDesk.Caller) async throws {
        let nonce = Data(repeating: 7, count: 32)
        let asked = DevicePairingRequest(
            method: .compare, commitment: Data(SHA256.hash(data: nonce)), name: "Pad", kind: .iPad,
            keys: PairedDeviceKeys(answer: JWK(P256.Signing.PrivateKey().publicKey)))
        guard case .pairing(let pairing, _) = try await access.answer(.startPairing(asked, by: caller)),
            case .pairing(let shown, _) = try await access.answer(.revealNonce(nonce, of: pairing.id, by: caller.key)),
            shown.state == .person
        else { throw ServiceError.invalidInput("the device can't ask") }
    }

    func pairPhone(with model: PairedDevicesModel) async throws {
        await model.add(by: .scan)
        try await ask(in: try window(of: model))
        await model.answer(try await question(of: model), allow: true)
        await model.endAdding()
    }

    func model(_ alerts: PairedDevicesModel.Alerts = PairedDevicesModel.Alerts()) -> PairedDevicesModel {
        PairedDevicesModel(
            service: access, alerts: alerts,
            timing: PairedDevicesModel.Timing(wait: .milliseconds(50), retry: .milliseconds(10)))
    }

    func ask(_ method: DevicePairingMethod = .scan, in window: PairedDevicesStatus.Window? = nil) async throws {
        let items = window?.link.flatMap { URLComponents(string: $0.text)?.queryItems }
        let secret = items?.first { $0.name == "s" }?.value.flatMap { Base64URL.decode($0) }
        let asked = DevicePairingRequest(
            method: method, secret: secret, name: "Phone", kind: .iPhone,
            keys: PairedDeviceKeys(answer: JWK(P256.Signing.PrivateKey().publicKey)))
        guard case .pairing = try await access.answer(.startPairing(asked, by: phone)) else {
            throw ServiceError.invalidInput("the device can't ask")
        }
    }

    func window(of model: PairedDevicesModel) throws -> PairedDevicesStatus.Window {
        guard case .window(let window)? = model.adding else {
            throw ServiceError.invalidInput("no window: \(String(describing: model.adding))")
        }
        return window
    }

    func question(of model: PairedDevicesModel) async throws -> PairedDevicesModel.Question {
        try await eventually(timeout: .seconds(10), every: .milliseconds(5)) {
            if case .question? = model.adding { true } else { false }
        }
        return try #require(model.question)
    }

    @Test func theSheetAddsADevice() async throws {
        var announced = 0
        let model = model(PairedDevicesModel.Alerts(announce: { _ in announced += 1 }))
        let following = model.follow()
        defer { following.cancel() }
        await model.add(by: .scan)
        let window = try window(of: model)
        #expect(window.link != nil && window.addresses.map(\.host) == ["studio.local", "192.168.1.20"])
        try await ask(in: window)
        let question = try await question(of: model)
        await model.answer(question, allow: true)
        guard case .added("Phone")? = model.adding else {
            Issue.record("\(String(describing: model.adding))")
            return
        }
        #expect(announced == 0, "the sheet shows the question")
        try await eventually(timeout: .seconds(10), every: .milliseconds(5)) { model.devices.count == 1 }
        await model.endAdding()
        #expect(model.adding == nil && model.failure == nil)

        await model.remove(try #require(model.devices.first))
        #expect(model.devices.isEmpty && store.book.removed.count == 1)
    }

    @Test func aRefusalEndsTheSheetsWindow() async throws {
        let model = model()
        let following = model.follow()
        defer { following.cancel() }
        await model.add(by: .scan)
        try await ask(in: try window(of: model))
        await model.answer(try await question(of: model), allow: false)
        guard case .over? = model.adding else {
            Issue.record("\(String(describing: model.adding))")
            return
        }
        #expect(store.book.devices.isEmpty)
        await model.endAdding()
        #expect(try await !isWindowOpen)
    }

    // The Mac takes 5 numbers in one window, and none after a person's no.
    @Test func aRefusedNumberClosesTheWindowWithTheSheet() async throws {
        let model = model()
        let following = model.follow()
        defer { following.cancel() }
        await model.add(by: .compare)
        try await compare(by: phone)
        await model.answer(try await question(of: model), allow: false)
        guard case .over? = model.adding else {
            Issue.record("\(String(describing: model.adding))")
            return
        }
        await model.endAdding()
        #expect(try await !isWindowOpen && model.adding == nil)
        await #expect(throws: ServiceError.self) { try await compare(by: phone) }
    }

    // Its new keys are another matter than the device the sheet waits for.
    @Test(arguments: [DevicePairingMethod.scan, .compare], [true, false])
    func aPairedDevicesQuestionGivesTheSheetItsWindowBack(_ method: DevicePairingMethod, _ allow: Bool) async throws {
        let model = model()
        let following = model.follow()
        defer { following.cancel() }
        try await pairPhone(with: model)
        await model.add(by: method)
        let window = try window(of: model)
        try await askAgain()
        await model.answer(try await question(of: model), allow: allow)
        #expect(try self.window(of: model) == window)
        await model.endAdding()
        #expect(try await !isWindowOpen)
    }

    @Test func aPairedDevicesQuestionOutlivesTheSheet() async throws {
        var announced: [UUID] = []
        let model = model(PairedDevicesModel.Alerts(announce: { announced.append($0.id) }))
        let following = model.follow()
        defer { following.cancel() }
        try await pairPhone(with: model)
        await model.add(by: .scan)
        try await askAgain()
        let question = try await question(of: model)
        #expect(announced.isEmpty)
        await model.endAdding()
        try await eventually(timeout: .seconds(10), every: .milliseconds(5)) { announced == [question.id] }
        #expect(try await !isWindowOpen)
    }

    @Test func aFailedAnswerIsShownWithItsQuestion() async throws {
        let model = model()
        let following = model.follow()
        defer { following.cancel() }
        await model.add(by: .scan)
        try await ask(in: try window(of: model))
        let question = try await question(of: model)
        store.failWrites(with: ServiceError.storageFailed("full"))
        await model.answer(question, allow: true)
        #expect(model.problem(with: question) != nil && model.failure == nil)
        guard case .question(let shown)? = model.adding, shown.id == question.id else {
            Issue.record("\(String(describing: model.adding))")
            return
        }
        store.failWrites(with: nil)
        await model.answer(question, allow: true)
        guard case .added? = model.adding else {
            Issue.record("\(String(describing: model.adding))")
            return
        }
        #expect(model.answerFailure == nil)
    }

    // The device gave up while the person read its number.
    @Test func anAnswerThatCameTooLateIsSaid() async throws {
        let model = model()
        await model.add(by: .scan)
        try await ask(in: try window(of: model))
        let following = model.follow()
        let question = try await question(of: model)
        following.cancel()
        await following.value
        try await access.closeDeviceWindow()
        await model.answer(question, allow: true)
        guard case .failed? = model.adding else {
            Issue.record("\(String(describing: model.adding))")
            return
        }
        #expect(store.book.devices.isEmpty)
        await model.endAdding()
        #expect(model.answerFailure == nil)
    }

    @Test func closingTheSheetClosesTheWindow() async throws {
        let model = model()
        await model.add(by: .compare)
        #expect(try window(of: model).link == nil)
        await model.endAdding()
        #expect(try await access.pairedDevicesStatus(after: nil, waiting: .zero).window == nil)
    }

    @Test func aFailedOpeningIsSaid() async throws {
        await access.stopped()
        let model = model()
        await model.add(by: .scan)
        guard case .failed? = model.adding else {
            Issue.record("\(String(describing: model.adding))")
            return
        }
    }

    @Test func aQuestionWithoutTheSheetIsAnnouncedOnceAndWithdrawn() async throws {
        let key = phone.key
        try store.save(
            PairedDeviceBook(devices: [
                PairedDevice(
                    id: key.id, name: "Phone", kind: .iPhone, fingerprint: key.fingerprint,
                    keys: PairedDeviceKeys(answer: JWK(P256.Signing.PrivateKey().publicKey)), pairedAt: .now)
            ]))
        // Another osmatesd, which reads the book anew.
        let access = DeviceAccess(
            store: store, keys: FakeMacRemoteKeyStore(), audit: FakeAuditRecorder(), surroundings: .studio,
            timing: DeviceAccess.Timing(poll: .milliseconds(2)))
        _ = try await access.answer(.serving(DeviceListenerReport(key: mac, port: 7341)))
        var announced: [UUID] = []
        var withdrawn: [UUID] = []
        let model = PairedDevicesModel(
            service: access,
            alerts: PairedDevicesModel.Alerts(
                announce: { announced.append($0.id) }, withdraw: { withdrawn.append($0) }),
            timing: PairedDevicesModel.Timing(wait: .milliseconds(50), retry: .milliseconds(10)))
        let following = model.follow()
        defer { following.cancel() }
        let asked = DevicePairingRequest(
            method: .again, name: "Phone", kind: .iPhone,
            keys: PairedDeviceKeys(answer: JWK(P256.Signing.PrivateKey().publicKey)))
        _ = try await access.answer(.startPairing(asked, by: phone))
        try await eventually(timeout: .seconds(10), every: .milliseconds(5)) { model.question != nil }
        let question = try #require(model.question)
        #expect(announced == [question.id] && question.digits == nil && model.adding == nil)
        await model.answer(question, allow: true)
        #expect(withdrawn == [question.id] && model.question == nil && model.failure == nil)
    }

    @Test func aLinkNamesItsQuestionAlone() {
        let id = UUID()
        let link = PairedDevicesModel.link(to: id)
        #expect(PairedDevicesModel.question(in: link) == id)
        for text in [
            "osmates://device/", "osmates://device/\(id)?allow=1", "osmates://device/\(id)/x", "osmates://pair/\(id)",
            "https://device/\(id)", "osmates://device:1/\(id)",
        ] {
            #expect(URL(string: text).flatMap(PairedDevicesModel.question(in:)) == nil, "\(text)")
        }
    }
}
