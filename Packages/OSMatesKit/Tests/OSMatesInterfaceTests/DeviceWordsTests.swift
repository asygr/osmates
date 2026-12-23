import CryptoKit
import Foundation
import OSMatesDomain
import OSMatesPresentation
import Testing

@testable import OSMatesInterface

@MainActor @Suite struct DeviceWordsTests {
    static func question(digits: String?) -> PairedDevicesModel.Question {
        PairedDevicesModel.Question(
            id: UUID(), name: "Lan’s iPhone", kind: .iPhone, model: "iPhone18,1", address: "192.168.1.30",
            digits: digits, expiresAt: .now)
    }

    @Test func aQuestionNamesWhatItAsks() {
        #expect(
            DeviceQuestionView.title(of: Self.question(digits: "012345")) == "Allow “Lan’s iPhone” to use this Mac?")
        #expect(DeviceQuestionView.title(of: Self.question(digits: nil)) == "Let “Lan’s iPhone” use new keys?")
        #expect(DeviceWords.grouped("012345") == "012 345")
    }

    @Test func onlyAnIPhoneWithAWatchLosesIt() {
        func device(_ kind: PairedDevice.Kind, owner: RemoteDeviceID? = nil) -> PairedDevice {
            let key = DeviceTLSKey(P256.Signing.PrivateKey().publicKey)
            return PairedDevice(
                id: key.id, name: "Device", kind: kind, fingerprint: key.fingerprint,
                keys: PairedDeviceKeys(answer: JWK(P256.Signing.PrivateKey().publicKey)), pairedAt: .now, owner: owner)
        }
        let phone = device(.iPhone)
        let (watch, pad) = (device(.appleWatch, owner: phone.id), device(.iPad))
        let all = [phone, watch, pad]
        #expect(DeviceWords.removal(of: phone, among: all).contains("Apple Watch"))
        for other in [watch, pad] { #expect(!DeviceWords.removal(of: other, among: all).contains("Apple Watch")) }
        #expect(!DeviceWords.removal(of: phone, among: [phone, pad]).contains("Apple Watch"))
    }

    @Test func aRowSaysWhatTheDeviceIsAndWhenItWasUsed() {
        let key = DeviceTLSKey(P256.Signing.PrivateKey().publicKey)
        var device = PairedDevice(
            id: key.id, name: "iPad", kind: .iPad, fingerprint: key.fingerprint,
            keys: PairedDeviceKeys(answer: JWK(P256.Signing.PrivateKey().publicKey)), pairedAt: .now)
        #expect(DeviceWords.listed(device) == "iPad\nNot used yet")
        device.systemVersion = "iPadOS 27.3"
        device.lastUsedAt = .now
        #expect(DeviceWords.listed(device).hasPrefix("iPad, iPadOS 27.3\nLast used "))
    }
}
