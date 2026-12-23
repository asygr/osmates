import Crypto
import Foundation
import OSMatesDomain
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import Testing

@testable import OSMatesRemote

// osmatesd and the app work the digits and the QR code's link out apart, so they are held against each other.
@Suite struct PairingAgreementTests {
    @Test func bothSidesShowTheSameDigits() {
        for number in 0..<200 {
            let (mac, device) = (DeviceTLSKey.random(), DeviceTLSKey.random())
            let (secret, nonce) = (Data(repeating: UInt8(number), count: 32), Data(repeating: 9, count: 32))
            #expect(
                DevicePairingDigits.make(mac: mac, device: device, secret: secret, macNonce: nonce)
                    == PairingCode.digits(
                        macKeyDER: mac.spki, deviceKeyDER: device.spki, deviceSecret: secret, macNonce: nonce))
        }
    }

    @Test func theTrailNamesARefusalByTheContractsCode() {
        let reasons: [DeviceRefusalReason] = [
            .notPaired, .turnedOff, .confirmationImpossible, .keyReused, .keyInUse, .auditUnavailable, .pairingClosed,
            .pairingSecretWrong, .pairingBusy, .commitmentBroken, .noSuchPairing, .deviceKeyTaken, .notAnIPhone,
            .unreadable, .tooSoon(seconds: 1),
        ]
        for reason in reasons { #expect(ProblemError(reason).code.rawValue == reason.name) }
        for reason in [DeviceRefusalReason.outcomeUnknown, .notKept, .notAdmitted] {
            #expect(ProblemError(reason).code == .internalError, "\(reason.name) says more in the trail")
        }
    }

    // osmatesd holds a change against its request by the operation's name, and asks for no less than the document does.
    @Test func aChangeIsTheDocumentsOperation() throws {
        let watch = DeviceWatchRequest(
            name: "Watch", tlsKey: .random(), keys: PairedDeviceKeys(answer: JWK(P256.Signing.PrivateKey().publicKey)))
        let changes: [(DeviceChange, String)] = [
            (.rename("Phone"), Operations.UpdateDevice.id), (.remove, Operations.RemoveDevice.id),
            (.addWatch(watch), Operations.AddWatch.id),
            (.removeWatch(watch.tlsKey.id), Operations.RemoveWatch.id),
        ]
        for (change, operation) in changes {
            #expect(change.operation == operation)
            let rule = try #require(OperationRule.all[operation])
            #expect(change.needsConfirmation == (rule.risk == .confirm), "\(operation)")
        }
    }

    @Test func theAppReadsTheMacsLink() throws {
        let mac = DeviceTLSKey.random()
        let secret = Data((0..<32).map { UInt8($0) * 7 })
        let addresses = [
            ReachableAddress(host: "studio.local", port: 7341, kind: .localName),
            ReachableAddress(host: "fd00::20", port: 7341, kind: .localNetwork),
        ]
        let name = "Lan’s Mac & Studio + 1 #2"
        let link = try #require(DevicePairingLink(name: name, mac: mac, secret: secret, addresses: addresses))
        let read = try PairingLink(try #require(URL(string: link.text)))
        #expect(read.name == name && read.secret == secret)
        #expect(read.tlsKeyHash == Data(SHA256.hash(data: mac.spki)))
        #expect(read.addresses == ["studio.local:7341", "[fd00::20]:7341"])
        #expect("\(link)" == "osmates://pair" && String(reflecting: link) == "osmates://pair")
    }

    @Test func aLinkHoldsEightAddresses() throws {
        let addresses = (1...12).map { ReachableAddress(host: "10.0.0.\($0)", port: 7341, kind: .localNetwork) }
        let link = try #require(
            DevicePairingLink(name: "Mac", mac: .random(), secret: Data(count: 32), addresses: addresses))
        #expect(try PairingLink(try #require(URL(string: link.text))).addresses.count == 8)
        #expect(DevicePairingLink(name: "Mac", mac: .random(), secret: Data(count: 32), addresses: []) == nil)
    }
}
