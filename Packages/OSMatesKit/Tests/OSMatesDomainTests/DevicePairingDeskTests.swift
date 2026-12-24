import CryptoKit
import Foundation
import Testing

@testable import OSMatesDomain

// docs/remote-protocol.md section 4.
@Suite struct DevicePairingDeskTests {
    static let start = Date(timeIntervalSince1970: 1_800_000_000)
    static let secret = Data(repeating: 1, count: 32)
    static let macNonce = Data(repeating: 2, count: 32)
    static let mac = DeviceTLSKey(P256.Signing.PrivateKey().publicKey)

    var desk = DevicePairingDesk()
    let phone = DevicePairingDesk.Caller(
        key: DeviceTLSKey(P256.Signing.PrivateKey().publicKey), address: "192.168.1.30")
    let other = DevicePairingDesk.Caller(
        key: DeviceTLSKey(P256.Signing.PrivateKey().publicKey), address: "192.168.1.31")

    static func asked(
        _ method: DevicePairingMethod, secret: Data? = nil, nonce: Data? = nil,
        keys: PairedDeviceKeys = PairedDeviceBookTests.keys()
    ) -> DevicePairingRequest {
        DevicePairingRequest(
            method: method, secret: secret, commitment: nonce.map { Data(SHA256.hash(data: $0)) }, name: "Phone",
            kind: .iPhone, keys: keys)
    }

    mutating func start(
        _ asked: DevicePairingRequest, by caller: DevicePairingDesk.Caller, book: PairedDeviceBook = PairedDeviceBook(),
        after seconds: TimeInterval = 0
    ) throws -> DevicePairing {
        try desk.start(
            asked, by: caller, mac: Self.mac, book: book, at: Self.start + seconds, macNonce: Self.macNonce
        ).pairing
    }

    @Test mutating func aCodePairsOneDeviceOnce() throws {
        desk.open(.scan(secret: Self.secret), at: Self.start)
        let asked = Self.asked(.scan, secret: Self.secret)
        let pairing = try start(asked, by: phone)
        #expect(pairing.state == .person && pairing.macNonce == Self.macNonce)
        #expect(pairing.expiresAt == Self.start + 120)
        let question = try #require(desk.question(at: Self.start))
        #expect(
            question.digits
                == DevicePairingDigits.make(
                    mac: Self.mac, device: phone.key, secret: Self.secret, macNonce: Self.macNonce))
        #expect(try start(asked, by: phone) == pairing, "sent again after an answer that got lost")
        #expect(desk.window(at: Self.start) == nil, "the code is spent")
        #expect(throws: DevicePairingDesk.Problem.closed) { try start(asked, by: other) }

        #expect(desk.answer(pairing.id, allows: true, at: Self.start)?.asked == asked)
        #expect(try desk.own(pairing.id, by: phone.key).pairing(at: Self.start).state == .allowed)
        #expect(desk.answer(pairing.id, allows: false, at: Self.start) == nil, "answered once")
        #expect(throws: DevicePairingDesk.Problem.noSuchPairing) { try desk.own(pairing.id, by: other.key) }
    }

    @Test mutating func aWrongSecretLeavesTheCodeToTheOneWhoHasIt() throws {
        desk.open(.scan(secret: Self.secret), at: Self.start)
        #expect(throws: DevicePairingDesk.Problem.secretWrong) {
            try start(Self.asked(.scan, secret: Self.macNonce), by: other)
        }
        #expect(throws: DevicePairingDesk.Problem.secretWrong) { try start(Self.asked(.scan), by: other) }
        #expect(throws: DevicePairingDesk.Problem.closed) {
            try start(Self.asked(.compare, nonce: Self.secret), by: other)
        }
        _ = try start(Self.asked(.scan, secret: Self.secret), by: phone)
    }

    @Test mutating func aCodeIsOverAfterTwoMinutes() throws {
        desk.open(.scan(secret: Self.secret), at: Self.start)
        #expect(throws: DevicePairingDesk.Problem.closed) {
            try start(Self.asked(.scan, secret: Self.secret), by: phone, after: 120)
        }
    }

    @Test mutating func aNumberIsShownOnceTheNonceIs() throws {
        desk.open(.compare, at: Self.start)
        let pairing = try start(Self.asked(.compare, nonce: Self.secret), by: phone)
        #expect(pairing.state == .nonce && desk.question(at: Self.start) == nil)
        let revealed = try desk.reveal(
            Self.secret, of: pairing.id, by: phone.key, mac: Self.mac, at: Self.start)
        #expect(revealed.state == .person)
        #expect(
            desk.question(at: Self.start)?.digits
                == DevicePairingDigits.make(
                    mac: Self.mac, device: phone.key, secret: Self.secret, macNonce: Self.macNonce))
        #expect(
            try desk.reveal(Self.secret, of: pairing.id, by: phone.key, mac: Self.mac, at: Self.start) == revealed)
    }

    @Test mutating func aNonceThatWasNotPromisedEndsThePairing() throws {
        desk.open(.compare, at: Self.start)
        let pairing = try start(Self.asked(.compare, nonce: Self.secret), by: phone)
        #expect(throws: DevicePairingDesk.Problem.commitmentBroken) {
            try desk.reveal(Self.macNonce, of: pairing.id, by: phone.key, mac: Self.mac, at: Self.start)
        }
        #expect(throws: DevicePairingDesk.Problem.noSuchPairing) {
            try desk.reveal(Self.secret, of: pairing.id, by: phone.key, mac: Self.mac, at: Self.start)
        }
    }

    // One guess in a million each, five at the most in one window.
    @Test mutating func aWindowTakesFiveTries() throws {
        desk.open(.compare, at: Self.start)
        for number in 0..<5 {
            let pairing = try start(Self.asked(.compare, nonce: Data([UInt8(number)])), by: other)
            let wasWaiting = desk.cancel(pairing.id, by: other.key)
            #expect(wasWaiting)
        }
        #expect(desk.attemptsLeft == 0)
        #expect(throws: DevicePairingDesk.Problem.closed) {
            try start(Self.asked(.compare, nonce: Self.secret), by: phone)
        }
        desk.open(.compare, at: Self.start)
        _ = try start(Self.asked(.compare, nonce: Self.secret), by: phone)
    }

    @Test mutating func oneDeviceIsAskedAboutAtATime() throws {
        desk.open(.compare, at: Self.start)
        _ = try start(Self.asked(.compare, nonce: Self.secret), by: phone)
        #expect(throws: DevicePairingDesk.Problem.busy) {
            try start(Self.asked(.compare, nonce: Self.secret), by: other)
        }
        _ = try start(Self.asked(.compare, nonce: Self.secret), by: other, after: 121)
    }

    @Test mutating func aQuestionIsOverAfterItsTime() throws {
        desk.open(.scan(secret: Self.secret), at: Self.start)
        let pairing = try start(Self.asked(.scan, secret: Self.secret), by: phone)
        let late = Self.start + 120
        #expect(desk.question(at: late) == nil && desk.answer(pairing.id, allows: true, at: late) == nil)
        #expect(try desk.own(pairing.id, by: phone.key).pairing(at: late).state == .expired)
    }

    @Test mutating func closingTheWindowEndsItsQuestion() throws {
        desk.open(.scan(secret: Self.secret), at: Self.start)
        let pairing = try start(Self.asked(.scan, secret: Self.secret), by: phone)
        desk.close()
        #expect(desk.question(at: Self.start) == nil)
        #expect(try desk.own(pairing.id, by: phone.key).pairing(at: Self.start).state == .expired)
    }

    @Test mutating func aPairedDeviceAsksForNewKeysWithoutAWindow() throws {
        let paired = PairedDevice(
            id: phone.key.id, name: "Phone", kind: .iPhone, fingerprint: phone.key.fingerprint,
            keys: PairedDeviceBookTests.keys(), pairedAt: Self.start)
        let book = PairedDeviceBook(devices: [paired])
        #expect(throws: DevicePairingDesk.Problem.closed) { try start(Self.asked(.again), by: phone) }
        let pairing = try start(Self.asked(.again), by: phone, book: book)
        #expect(pairing.macNonce == nil && desk.question(at: Self.start)?.digits == nil)
        #expect(desk.answer(pairing.id, allows: false, at: Self.start) != nil)

        // Ten minutes of peace after a Don't Allow.
        #expect(throws: DevicePairingDesk.Problem.tooSoon(480)) {
            try start(Self.asked(.again), by: phone, book: book, after: 120)
        }
        _ = try start(Self.asked(.again), by: phone, book: book, after: 600)
    }

    @Test mutating func anotherDevicesKeysAreRefused() throws {
        let paired = PairedDeviceBookTests.device()
        desk.open(.scan(secret: Self.secret), at: Self.start)
        #expect(throws: DevicePairingDesk.Problem.keyInUse) {
            try start(
                Self.asked(.scan, secret: Self.secret, keys: paired.keys), by: phone,
                book: PairedDeviceBook(devices: [paired]))
        }
        var broken = PairedDeviceBookTests.keys()
        broken.answer.x = "AA"
        #expect(throws: DevicePairingDesk.Problem.unreadable) {
            try start(Self.asked(.scan, secret: Self.secret, keys: broken), by: phone)
        }
        #expect(desk.window(at: Self.start) != nil, "the code still waits for the device in the person's hand")
    }
}
