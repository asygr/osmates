import CryptoKit
import Foundation
import Testing

@testable import OSMatesDomain

// docs/remote-protocol.md sections 7 and 8.
@Suite struct DeviceRequestTests {
    static let start = Date(timeIntervalSince1970: 1_800_000_000)
    static let phone = PairedDeviceBookTests.device().id

    static func request(_ method: String = "POST", _ target: String = "/v1/machines", body: String = "a")
        -> DeviceRequest
    {
        DeviceRequest(
            device: phone, address: "192.168.1.30", operation: "createMachine", method: method, target: target,
            bodyDigest: Data(SHA256.hash(data: Data(body.utf8))))
    }

    @Test func aFingerprintIsOfOneRequestOnOneMac() {
        let key = SymmetricKey(size: .bits256)
        let first = Self.request().fingerprint(key)
        #expect(Self.request().fingerprint(key) == first)
        let others =
            [
                Self.request("PUT"), Self.request("POST", "/v1/machines?a=1"), Self.request(body: "b"),
            ].map { $0.fingerprint(key) } + [Self.request().fingerprint(SymmetricKey(size: .bits256))]
        #expect(!others.contains(first))
    }

    @Test func aNonceIsForOneRequestOfOneDeviceOnce() {
        var nonces = DeviceNonces()
        let (request, other) = (Data([1]), Data([2]))
        func add(_ text: String) { nonces.add(text, for: Self.phone, about: request, at: Self.start) }
        func take(_ text: String, about: Data, after: TimeInterval = 0, by device: RemoteDeviceID = Self.phone) -> Bool
        {
            nonces.take(text, by: device, about: about, at: Self.start + after)
        }
        add("a")
        #expect(!take("a", about: request, by: PairedDeviceBookTests.device().id))
        #expect(take("a", about: request))
        #expect(!take("a", about: request), "spent")
        add("b")
        #expect(!take("b", about: other))
        #expect(!take("b", about: request), "spent on the wrong request")
        add("c")
        #expect(!take("c", about: request, after: 120))
        for number in 0...16 { add("\(number)") }
        #expect(!take("0", about: request), "sixteen are kept")
        #expect(take("1", about: request) && take("16", about: request))
        nonces.forget(Self.phone)
        #expect(!take("2", about: request))
    }

    @Test func aSignatureIsOfItsKeyAndItsBase() throws {
        let key = P256.Signing.PrivateKey()
        let base = Data("base".utf8)
        let signature = DeviceSignature(
            nonce: "n", keyID: "k", macID: "m", signed: base, signature: try key.signature(for: base).rawRepresentation)
        #expect(signature.isValid(for: JWK(key.publicKey)))
        #expect(!signature.isValid(for: JWK(P256.Signing.PrivateKey().publicKey)))
        var other = signature
        other.signed = Data("other".utf8)
        #expect(!other.isValid(for: JWK(key.publicKey)))
        other.signature = Data([1])
        #expect(!other.isValid(for: JWK(key.publicKey)))
    }

    // What anyone on the network can find this Mac at, and no machine's network among it.
    @Test func theMacsAddressesAreItsNetworksAlone() {
        func range(_ interface: String, _ address: String, _ prefix: Int, isVPN: Bool = false) -> HostInterfaceRange {
            HostInterfaceRange(
                interface: interface, address: IPAddress(address)!, prefixLength: prefix,
                isLoopback: interface == "lo0", isPointToPoint: isVPN)
        }
        let found = ReachableAddress.list(
            localName: "studio",
            interfaces: [
                range("lo0", "127.0.0.1", 8), range("en0", "fd00::20", 64), range("en0", "fe80::1", 64),
                range("en0", "192.168.1.20", 24), range("en1", "169.254.3.4", 16),
                range("bridge100", "10.77.0.1", 24), range("utun4", "100.101.102.103", 32, isVPN: true),
            ], services: ["en0", "en1"], machineNetworks: [IPRange("10.77.0.0/24")!], port: 7341)
        #expect(
            found.map(\.text) == [
                "studio.local:7341", "192.168.1.20:7341", "100.101.102.103:7341", "[fd00::20]:7341",
            ])
        #expect(found.map(\.kind) == [.localName, .localNetwork, .vpn, .localNetwork])
    }
}
