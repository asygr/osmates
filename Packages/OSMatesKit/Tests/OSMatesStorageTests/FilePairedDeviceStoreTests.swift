import CryptoKit
import Foundation
import OSMatesDomain
import OSMatesStorage
import Testing

@Suite struct FilePairedDeviceStoreTests {
    static let start = Date(timeIntervalSince1970: 1_800_000_000)
    let folder = FileRemoteStoreTests.folder()
    var store: FilePairedDeviceStore { FilePairedDeviceStore(folder: folder) }
    var requests: URL { folder.appending(path: "Requests") }

    static func device() -> PairedDevice {
        let key = DeviceTLSKey(P256.Signing.PrivateKey().publicKey)
        return PairedDevice(
            id: key.id, name: "Phone", kind: .iPhone, model: "iPhone18,1", fingerprint: key.fingerprint,
            keys: PairedDeviceKeys(answer: JWK(P256.Signing.PrivateKey().publicKey)), pairedAt: start)
    }

    static func attempt(of device: RemoteDeviceID, _ key: String) -> DeviceAttempt {
        DeviceAttempt(device: device, key: key, fingerprint: Data([1]), startedAt: start, line: 7)
    }

    private func mode(_ file: URL) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
    }

    @Test func keepsTheDevicesOwnerOnly() throws {
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        #expect(try store.load() == PairedDeviceBook())
        let phone = Self.device()
        var book = PairedDeviceBook(devices: [phone, Self.device()])
        _ = book.remove(book.devices[1].id)
        try store.save(book)
        #expect(try store.load() == book)
        #expect(try mode(folder.appending(path: "paired-devices.json")) == 0o600 && mode(folder) == 0o700)
    }

    @Test func keepsARequestWithItsAnswer() throws {
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let (phone, other) = (Self.device().id, Self.device().id)
        var attempt = Self.attempt(of: phone, "../../escape-0000000")
        try store.save(attempt)
        #expect(try store.attempt(of: phone, key: attempt.key) == attempt)
        #expect(try store.attempt(of: other, key: attempt.key) == nil)
        attempt.state = .answered(
            DeviceAnswer(status: 201, fields: [.init(name: "Location", value: "/v1/jobs/1")], body: Data("{}".utf8)))
        try store.save(attempt)
        #expect(try store.attempt(of: phone, key: attempt.key) == attempt)
        let files = try FileManager.default.contentsOfDirectory(
            at: requests.appending(path: phone.rawValue), includingPropertiesForKeys: nil)
        #expect(files.count == 1 && files[0].lastPathComponent.count == 69, "the client's text names no file")
        #expect(try mode(files[0]) == 0o600)

        try store.removeAttempt(of: phone, key: attempt.key)
        try store.removeAttempt(of: phone, key: attempt.key)
        #expect(try store.attempt(of: phone, key: attempt.key) == nil)
    }

    @Test func aDevicesRequestsGoWithIt() throws {
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let (phone, other) = (Self.device().id, Self.device().id)
        for device in [phone, other] { try store.save(Self.attempt(of: device, "0123456789abcdef")) }
        try store.removeAttempts(of: phone)
        try store.removeAttempts(of: phone)
        #expect(try store.attempt(of: phone, key: "0123456789abcdef") == nil)
        #expect(try store.attempt(of: other, key: "0123456789abcdef") != nil)
    }

    @Test func aRequestIsForgottenAfterADay() throws {
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let phone = Self.device().id
        try store.removeOldAttempts(at: .now)
        try store.save(Self.attempt(of: phone, "0123456789abcdef"))
        try store.removeOldAttempts(at: .now + DeviceAttempt.lifetime - 60)
        #expect(try store.attempt(of: phone, key: "0123456789abcdef") != nil)
        try store.removeOldAttempts(at: .now + DeviceAttempt.lifetime + 60)
        #expect(try store.attempt(of: phone, key: "0123456789abcdef") == nil)
    }

    @Test func aDevicesOldestRequestsMakeRoom() throws {
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let phone = Self.device().id
        try store.save(Self.attempt(of: phone, "the-first-of-them"))
        let device = requests.appending(path: phone.rawValue)
        let first = try #require(
            FileManager.default.contentsOfDirectory(at: device, includingPropertiesForKeys: nil).first)
        try FileManager.default.setAttributes([.modificationDate: Date.distantPast], ofItemAtPath: first.path)
        for number in 1..<DeviceAttempt.perDevice {
            try Data("{}".utf8).write(to: device.appending(path: "\(number).json"))
        }
        #expect(try store.attempt(of: phone, key: "the-first-of-them") != nil)
        try store.save(Self.attempt(of: phone, "0123456789abcdef"))
        #expect(try store.attempt(of: phone, key: "the-first-of-them") == nil)
        #expect(try store.attempt(of: phone, key: "0123456789abcdef") != nil)
        #expect(
            try FileManager.default.contentsOfDirectory(at: device, includingPropertiesForKeys: nil).count
                == DeviceAttempt.perDevice)
    }
}
