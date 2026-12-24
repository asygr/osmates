import CryptoKit
import Foundation
import HTTPTypes
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import OpenAPIRuntime
import Testing

@testable import OSMatesFakeMac

@Suite(.timeLimit(.minutes(1))) struct PairingTests {
    typealias Schemas = Components.Schemas

    // A phone, or somebody who says so.
    struct Phone {
        var name = "iPhone"
        let tls = P256.Signing.PrivateKey()
        var answer = P256.Signing.PrivateKey()
        let nonce = Data((0..<32).map { _ in UInt8.random(in: .min ... .max) })
        var caller: Caller { Caller(id: tls.publicKey.thumbprint, kind: .anyone, tlsKey: tls.publicKey) }

        func request(_ method: Schemas.PairingRequest.MethodPayload, secret: Data? = nil) -> Schemas.PairingRequest {
            .init(
                method: method, secret: secret?.base64URL,
                commitment: method == .compare ? PairingCode.commitment(to: nonce) : nil,
                device: .init(name: name, kind: .init(.iPhone)), keys: .init(answer: .init(answer.publicKey)))
        }
    }

    let clock = FakeClock()
    let mac: FakeMac
    let secret = Data(repeating: 7, count: 32)

    init() throws { mac = try FakeMac(caller: nil, now: clock.read) }

    func start(_ phone: Phone, _ request: Schemas.PairingRequest) async throws(RemoteFailure) -> Schemas.Pairing {
        mac.transport.connect(as: phone.caller)
        return try await RemoteFailure.catching {
            try await mac.client([ProblemMiddleware()]).startPairing(body: .json(request)).created.body.json
        }
    }

    func refusal(_ phone: Phone, _ request: Schemas.PairingRequest) async -> String? {
        do { _ = try await start(phone, request) } catch { return error.problem?.code.text }
        return nil
    }

    func digits(on phone: Phone, _ pairing: Schemas.Pairing, _ secret: Data) throws -> String {
        PairingCode.digits(
            macKeyDER: mac.api.desk.tlsKey.publicKey.derRepresentation,
            deviceKeyDER: phone.tls.publicKey.derRepresentation,
            deviceSecret: secret, macNonce: try #require(pairing.macNonce.flatMap { Data(base64URL: $0) }))
    }

    @Test func bothScreensShowTheSameDigitsAfterAScan() async throws {
        let phone = Phone()
        mac.api.desk.open(.scan(secret: secret))
        let pairing = try await start(phone, phone.request(.scan, secret: secret))
        #expect(pairing.state.known == .person)
        #expect(mac.api.desk.question?.digits == (try digits(on: phone, pairing, secret)))
        mac.api.desk.answer(allows: true)
        #expect(mac.api.desk.device(phone.caller.id)?.name == "iPhone")
    }

    // Somebody with a photograph of the code is first. The phone in the person's hand has no digits to show then, and
    // digits worked out for its key aren't the ones on the Mac.
    @Test func aPhotographedCodeShowsOtherDigits() async throws {
        let (thief, phone) = (Phone(), Phone())
        mac.api.desk.open(.scan(secret: secret))
        let stolen = try await start(thief, thief.request(.scan, secret: secret))
        #expect(await refusal(phone, phone.request(.scan, secret: secret)) == "pairingClosed")
        #expect(mac.api.desk.question?.digits == (try digits(on: thief, stolen, secret)))
        #expect(mac.api.desk.question?.digits != (try digits(on: phone, stolen, secret)))
    }

    @Test func aWindowTakesOnlyItsMethod() async throws {
        let phone = Phone()
        #expect(await refusal(phone, phone.request(.compare)) == "pairingClosed")
        mac.api.desk.open(.scan(secret: secret))
        #expect(await refusal(phone, phone.request(.compare)) == "pairingClosed")
        #expect(
            await refusal(phone, phone.request(.scan, secret: Data(repeating: 8, count: 32))) == "pairingSecretWrong")
        #expect(await refusal(phone, phone.request(.scan)) == "pairingSecretWrong")
        #expect(await refusal(phone, phone.request(.again)) == "pairingClosed")
        #expect(mac.api.desk.question == nil)
        _ = try await start(phone, phone.request(.scan, secret: secret))
        mac.api.desk.open(.compare)
        #expect(await refusal(phone, phone.request(.scan, secret: secret)) == "pairingClosed")
    }

    @Test func theComparedNumber() async throws {
        let phone = Phone()
        mac.api.desk.open(.compare)
        let pairing = try await start(phone, phone.request(.compare))
        #expect(pairing.state.known == .nonce && mac.api.desk.question == nil)
        #expect(await refusal(Phone(), Phone().request(.compare)) == "pairingBusy")
        let client = mac.client([ProblemMiddleware()])
        mac.transport.connect(as: phone.caller)
        let shown = try await client.revealPairingNonce(
            path: .init(pairingId: pairing.id), body: .json(.init(nonce: phone.nonce.base64URL))
        ).ok.body.json
        #expect(shown.state.known == .person)
        #expect(mac.api.desk.question?.digits == (try digits(on: phone, pairing, phone.nonce)))
    }

    @Test func aStrangerGetsInOnlyWhileSomebodyWaits() async throws {
        let (phone, stranger) = (Phone(), Phone())
        let desk = mac.api.desk
        #expect(!desk.admits(stranger.tls.publicKey))
        desk.open(.scan(secret: secret))
        #expect(desk.admits(stranger.tls.publicKey))
        _ = try await start(phone, phone.request(.scan, secret: secret))
        #expect(!desk.admits(stranger.tls.publicKey) && desk.admits(phone.tls.publicKey))
        desk.answer(allows: true)
        desk.remove(phone.caller.id)
        // It is let in to be told, with a 401.
        #expect(desk.admits(phone.tls.publicKey) && !desk.admits(stranger.tls.publicKey))
    }

    @Test func aStrangersOwnPairingLetsItInUntilItEnds() async throws {
        let desk = mac.api.desk
        for isRefused in [true, false] {
            let phone = Phone()
            desk.open(.scan(secret: secret))
            _ = try await start(phone, phone.request(.scan, secret: secret))
            if isRefused { desk.answer(allows: false) }
            clock.advance(119)
            #expect(desk.admits(phone.tls.publicKey))
            clock.advance(1)
            #expect(!desk.admits(phone.tls.publicKey))
        }
    }

    @Test func aRefusedDeviceAsksAgainTenMinutesLater() async throws {
        var phone = Phone()
        let desk = mac.api.desk
        desk.open(.scan(secret: secret))
        _ = try await start(phone, phone.request(.scan, secret: secret))
        desk.answer(allows: true)
        phone.answer = P256.Signing.PrivateKey()
        _ = try await start(phone, phone.request(.again))
        desk.answer(allows: false)
        phone.answer = P256.Signing.PrivateKey()
        #expect(await refusal(phone, phone.request(.again)) == "tooManyRequests")
        clock.advance(599)
        #expect(await refusal(phone, phone.request(.again)) == "tooManyRequests")
        clock.advance(1)
        #expect(await refusal(phone, phone.request(.again)) == nil)
    }

    @Test func newKeysTakeThePlaceOfTheOldOnes() async throws {
        var phone = Phone()
        let desk = mac.api.desk
        desk.open(.scan(secret: secret))
        _ = try await start(phone, phone.request(.scan, secret: secret))
        desk.answer(allows: true)
        let old = phone.answer.publicKey.thumbprint
        #expect(desk.signer(old) == phone.caller.id)

        phone.answer = P256.Signing.PrivateKey()
        mac.transport.connect(as: Caller(id: phone.caller.id, kind: .device, tlsKey: phone.tls.publicKey))
        let pairing = try await mac.client([ProblemMiddleware()]).startPairing(body: .json(phone.request(.again)))
            .created.body.json
        #expect(pairing.macNonce == nil && desk.signer(old) == phone.caller.id)
        desk.answer(allows: true)
        #expect(desk.signer(old) == nil)
        #expect(desk.signer(phone.answer.publicKey.thumbprint) == phone.caller.id)
        desk.remove(phone.caller.id)
        #expect(desk.signer(phone.answer.publicKey.thumbprint) == nil)
    }

    // MARK: - Waiting and ending

    @Test func aLongPollEndsWhenThePersonAnswers() async throws {
        let phone = Phone()
        let desk = mac.api.desk
        desk.open(.scan(secret: secret))
        let id = try await start(phone, phone.request(.scan, secret: secret)).id
        async let answer = mac.client().getPairing(path: .init(pairingId: id), query: .init(wait: 30)).ok.body.json
        let limit = ContinuousClock.now + .seconds(30)
        while desk.waiterCount == 0 {
            try #require(ContinuousClock.now < limit, "nobody waits")
            try await Task.sleep(for: .milliseconds(2))
        }
        desk.answer(allows: true)
        let pairing = try await answer
        #expect(pairing.state.known == .allowed)
        #expect(pairing.mac?.id == mac.id && pairing.device?.id == phone.caller.id)
        #expect(desk.waiterCount == 0)
    }

    func state(_ id: String) async -> String? {
        do {
            return try await RemoteFailure.catching {
                try await mac.client([ProblemMiddleware()]).getPairing(path: .init(pairingId: id)).ok.body.json.state
                    .text
            }
        } catch { return error.problem?.code.text }
    }

    @Test func aPairingIsItsCallersAlone() async throws {
        let phone = Phone()
        mac.api.desk.open(.scan(secret: secret))
        let id = try await start(phone, phone.request(.scan, secret: secret)).id
        #expect(await state(id) == "person")
        mac.transport.connect(as: Phone().caller)
        #expect(await state(id) == "noSuchPairing")
        _ = try await mac.client().cancelPairing(path: .init(pairingId: id)).noContent
        mac.transport.connect(as: phone.caller)
        #expect(await state(id) == "person")
        _ = try await mac.client().cancelPairing(path: .init(pairingId: id)).noContent
        #expect(await state(id) == "noSuchPairing" && mac.api.desk.question == nil)
    }

    @Test func aWindowAndAPairingEnd() async throws {
        let phone = Phone()
        let desk = mac.api.desk
        desk.open(.scan(secret: secret))
        clock.advance(120)
        #expect(!desk.admits(phone.tls.publicKey))
        #expect(await refusal(phone, phone.request(.scan, secret: secret)) == "pairingClosed")

        desk.open(.compare)
        clock.advance(299)
        let id = try await start(phone, phone.request(.compare)).id
        clock.advance(120)
        #expect(await state(id) == "expired")
        #expect(await refusal(phone, phone.request(.compare)) == "pairingClosed")
    }

    @Test func aWindowTakesFiveComparisons() async throws {
        let desk = mac.api.desk
        desk.open(.compare)
        for _ in 0..<5 {
            let phone = Phone()
            let id = try await start(phone, phone.request(.compare)).id
            let refusal = await reveal(Phone().nonce, of: id)
            #expect(refusal == "commitmentBroken")
        }
        #expect(await refusal(Phone(), Phone().request(.compare)) == "pairingClosed")
    }

    func reveal(_ nonce: Data, of id: String) async -> String? {
        do {
            _ = try await RemoteFailure.catching {
                try await mac.client([ProblemMiddleware()]).revealPairingNonce(
                    path: .init(pairingId: id), body: .json(.init(nonce: nonce.base64URL))
                ).ok
            }
        } catch { return error.problem?.code.text }
        return nil
    }

    @Test func aKeyThatIsNoneIsRefused() async throws {
        let phone = Phone()
        mac.api.desk.open(.scan(secret: secret))
        let request = phone.request(.scan, secret: secret)
        var wrong = request.keys.answer
        wrong.y = wrong.x
        for key in [\Schemas.DeviceKeys.confirmation, \.sealing] {
            var request = request
            request.keys[keyPath: key] = wrong
            #expect(await refusal(phone, request) == "invalidRequest")
        }
        #expect(await refusal(phone, request) == nil)
    }

    @Test func aPairingRequestHasSixteenKilobytes() async throws {
        let phone = Phone()
        mac.api.desk.open(.scan(secret: secret))
        func refusal(bytes: Int) async throws -> String? {
            var request = phone.request(.scan, secret: secret)
            let rest = try JSONEncoder().encode(request).count - request.device.name.utf8.count
            request.device.name = String(repeating: "a", count: bytes - rest)
            let body = try JSONEncoder().encode(request)
            #expect(body.count == bytes)
            mac.transport.connect(as: phone.caller)
            let (response, answer) = try await mac.transport.send(
                HTTPRequest(
                    method: .post, scheme: nil, authority: nil, path: "/v1/pairings",
                    headerFields: [.contentType: "application/json", .accept: "application/json"]),
                body: HTTPBody(body), baseURL: URL(string: "/")!, operationID: "")
            guard response.status != .created else { return nil }
            return try await JSONDecoder().decode(
                Schemas.Problem.self, from: Data(collecting: try #require(answer), upTo: 4096)
            ).code.text
        }
        #expect(try await refusal(bytes: 16 * 1024 + 1) == "tooLarge")
        #expect(try await refusal(bytes: 16 * 1024) == nil)
    }

    @Test func anotherDevicesKeyIsRefused() async throws {
        let first = Phone()
        var second = Phone()
        second.answer = first.answer
        let desk = mac.api.desk
        desk.open(.scan(secret: secret))
        _ = try await start(first, first.request(.scan, secret: secret))
        desk.answer(allows: true)
        desk.open(.scan(secret: secret))
        #expect(await refusal(second, second.request(.scan, secret: secret)) == "keyInUse")
    }

    // An iPhone's own Watch, by keys no other device has. It goes with the iPhone.
    @Test func anIPhoneAddsItsWatch() async throws {
        let (phone, confirmation) = (Phone(), P256.Signing.PrivateKey())
        let desk = mac.api.desk
        func connect(_ kind: Schemas.DeviceKind.Value1Payload) {
            desk.pair(
                phone.caller.id, name: "iPhone", kind: .init(kind),
                keys: .init(
                    answer: .init(phone.answer.publicKey), confirmation: .init(confirmation.publicKey)))
            mac.transport.connect(
                as: Caller(id: phone.caller.id, kind: .device, confirmationKey: confirmation.publicKey))
        }
        let client = mac.client([
            ProblemMiddleware(),
            ConfirmationMiddleware(macID: mac.id, keyID: confirmation.publicKey.thumbprint) {
                try confirmation.signature(for: $0).rawRepresentation
            },
        ])
        func add(_ request: Schemas.WatchRequest) async throws(RemoteFailure) -> Schemas.Device {
            try await RemoteFailure.catching {
                try await client.addWatch(
                    headers: .init(idempotencyKey: "\"\(UUID().uuidString)\""), body: .json(request)
                ).created.body.json
            }
        }
        let tls = P256.Signing.PrivateKey()
        func request(answer: P256.Signing.PublicKey = P256.Signing.PrivateKey().publicKey) -> Schemas.WatchRequest {
            .init(
                name: "Apple Watch", tlsKey: .init(tls.publicKey), answerKey: .init(answer),
                sealingKey: .init(P256.KeyAgreement.PrivateKey().publicKey))
        }
        connect(.iPad)
        #expect(
            await #expect(throws: RemoteFailure.self) { try await add(request()) }?.problem?.code.known == .notAnIPhone)
        connect(.iPhone)
        let taken = await #expect(throws: RemoteFailure.self) { try await add(request(answer: phone.answer.publicKey)) }
        #expect(taken?.problem?.code.known == .keyInUse)
        let watch = try await add(request())
        #expect(watch.id == tls.publicKey.thumbprint && watch.kind.known == .appleWatch && !watch.canConfirm)
        #expect(desk.callerKind(of: watch.id) == .watch)
        #expect(try await client.getDevice().ok.body.json.watches.map(\.id) == [watch.id])

        _ = try await client.removeWatch(path: .init(watchId: watch.id)).noContent
        #expect(!desk.isPaired(watch.id))
        _ = try await add(request())
        _ = try await client.removeDevice().noContent
        #expect(!desk.isPaired(watch.id))
    }
}
