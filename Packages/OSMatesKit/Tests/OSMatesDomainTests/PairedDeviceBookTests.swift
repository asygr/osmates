import CryptoKit
import Foundation
import Testing

@testable import OSMatesDomain

@Suite struct PairedDeviceBookTests {
    static func keys(confirmation: P256.Signing.PublicKey? = nil) -> PairedDeviceKeys {
        PairedDeviceKeys(
            answer: JWK(P256.Signing.PrivateKey().publicKey), sealing: JWK(P256.KeyAgreement.PrivateKey().publicKey),
            confirmation: confirmation.map { JWK($0) })
    }

    static func device(_ kind: PairedDevice.Kind = .iPhone, of owner: PairedDevice? = nil) -> PairedDevice {
        let key = DeviceTLSKey(P256.Signing.PrivateKey().publicKey)
        return PairedDevice(
            id: key.id, name: "\(kind)", kind: kind, fingerprint: key.fingerprint, keys: keys(), pairedAt: .now,
            owner: owner?.id)
    }

    @Test func aRemovedDeviceIsToldUntilItPairsAgain() {
        let (phone, other) = (Self.device(), Self.device())
        var book = PairedDeviceBook(devices: [phone, other])
        #expect(book.remove(phone.id) == [phone])
        #expect(book.devices == [other] && book.removed == [phone.fingerprint])
        #expect(book.remove(phone.id).isEmpty && book.removed == [phone.fingerprint], "once")
        book.add(phone)
        #expect(book.devices == [other, phone] && book.removed.isEmpty)
    }

    @Test func aWatchGoesWithItsIPhone() {
        let phone = Self.device()
        let watch = Self.device(.appleWatch, of: phone)
        var book = PairedDeviceBook(devices: [phone, watch])
        #expect(book.watches(of: phone.id) == [watch])
        #expect(book.remove(watch.id) == [watch] && book.devices == [phone])
        book.add(watch)
        #expect(Set(book.remove(phone.id)) == [phone, watch] && book.devices.isEmpty)
        #expect(Set(book.removed) == [phone.fingerprint, watch.fingerprint])
    }

    @Test func theLastRemovedAreKept() {
        let keys = (0..<PairedDeviceBook.removedKept).map { DeviceFingerprint(spki: Data("\($0)".utf8)) }
        let phone = Self.device()
        var book = PairedDeviceBook(devices: [phone], removed: keys)
        _ = book.remove(phone.id)
        #expect(book.removed == Array(keys.dropFirst()) + [phone.fingerprint])
    }

    @Test func aDeviceThatPairsAnewKeepsItsPlace() {
        let (first, second) = (Self.device(), Self.device())
        var book = PairedDeviceBook(devices: [first, second])
        var anew = first
        anew.name = "New name"
        book.add(anew)
        #expect(book.devices == [anew, second])
    }

    // A signature names its key, so no two devices sign with one.
    @Test func aKeyIsOneDevicesAlone() {
        let phone = Self.device()
        let book = PairedDeviceBook(devices: [phone])
        #expect(!book.isTaken(phone.keys, by: phone.id), "its own")
        #expect(book.isTaken(phone.keys, by: Self.device().id))
        #expect(!book.isTaken(Self.keys(), by: Self.device().id))
        var confirming = Self.keys()
        confirming.confirmation = phone.keys.answer
        #expect(book.isTaken(confirming, by: Self.device().id))
    }

    @Test func aTLSKeyHasOneForm() throws {
        let key = P256.Signing.PrivateKey().publicKey
        let tls = try #require(DeviceTLSKey(spki: key.derRepresentation))
        #expect(tls.id.rawValue == JWK(key).thumbprint && tls.id.rawValue.count == 43)
        #expect(tls.fingerprint == DeviceFingerprint(spki: key.derRepresentation))
        #expect(DeviceTLSKey(spki: key.derRepresentation + [0]) == nil)
        #expect(DeviceTLSKey(spki: P384.Signing.PrivateKey().publicKey.derRepresentation) == nil)
        #expect(DeviceTLSKey(spki: Data()) == nil)
        let coded = try JSONEncoder().encode(tls)
        #expect(try JSONDecoder().decode(DeviceTLSKey.self, from: coded) == tls)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(DeviceTLSKey.self, from: JSONEncoder().encode(Data([1])))
        }
    }

    @Test func aPointOffTheCurveIsNoKey() {
        #expect(Self.keys(confirmation: P256.Signing.PrivateKey().publicKey).areKeys)
        var keys = Self.keys()
        keys.answer.x = Base64URL.encode(Data(repeating: 0xFF, count: 32))
        #expect(!keys.areKeys)
        keys = Self.keys()
        keys.sealing?.y = "AA"
        #expect(!keys.areKeys)
    }
}
