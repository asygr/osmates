import CryptoKit
import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesExpectations
import OSMatesPlatform
import OSMatesTesting
import Security
import SwiftASN1
import Synchronization
import Testing
import X509

@testable import OSMatesRemote

// The certificate, Web Push and the service behind the page at the tailnet name (ADR-0174), against fakes of osmatesd, Tailscale and the push services.
@Suite(.timeLimit(.minutes(1))) struct TailnetWebTests {
    static let site = TailnetName("studio.tail1234.ts.net")!
    // A certificate for the name as Tailscale's command writes it: the chain, then the key.
    static func pem(
        for name: String = "studio.tail1234.ts.net", key: P256.Signing.PrivateKey = P256.Signing.PrivateKey(),
        signer: P256.Signing.PrivateKey? = nil, notValidAfter: Date = .now.addingTimeInterval(90 * 86400)
    ) throws -> String {
        let issuer = signer ?? key
        let certificate = try Certificate(
            version: .v3, serialNumber: Certificate.SerialNumber(), publicKey: Certificate.PublicKey(key.publicKey),
            notValidBefore: notValidAfter.addingTimeInterval(-91 * 86400), notValidAfter: notValidAfter,
            issuer: try DistinguishedName { CommonName("Test CA") },
            subject: try DistinguishedName { CommonName(name) },
            signatureAlgorithm: .ecdsaWithSHA256,
            extensions: try Certificate.Extensions {
                SubjectAlternativeNames([.dnsName(name)])
                try ExtendedKeyUsage([.serverAuth])
            },
            issuerPrivateKey: Certificate.PrivateKey(issuer))
        return try certificate.serializeAsPEM().pemString + "\n" + key.pemRepresentation + "\n"
    }

    // MARK: - The certificate

    @Test func tailscalesCertificateBecomesAnIdentityInMemoryWhoseKeySigns() throws {
        let identity = try TailnetIdentity(pem: Self.pem(), name: Self.site)
        #expect(identity.chain.count == 1)
        var key: SecKey?
        #expect(SecIdentityCopyPrivateKey(identity.identity, &key) == errSecSuccess)
        let signature = try #require(key).signs()
        #expect(signature)
        #expect(identity.notValidAfter > .now)
    }

    @Test func aCertificateForAnotherNameOrKeyOrExpiredIsRefused() throws {
        #expect(throws: TailnetIdentity.Failure.notForName("studio.tail1234.ts.net")) {
            try TailnetIdentity(pem: Self.pem(for: "laptop.tail1234.ts.net"), name: Self.site)
        }
        let certificateOnly = try Self.pem().components(separatedBy: "-----BEGIN PRIVATE KEY-----")[0]
        #expect(throws: TailnetIdentity.Failure.noKey) { try TailnetIdentity(pem: certificateOnly, name: Self.site) }
        let other = P256.Signing.PrivateKey().pemRepresentation
        #expect(throws: TailnetIdentity.Failure.keyMismatch) {
            try TailnetIdentity(pem: certificateOnly + other, name: Self.site)
        }
        #expect(throws: TailnetIdentity.Failure.expired) {
            try TailnetIdentity(pem: Self.pem(notValidAfter: .now.addingTimeInterval(-60)), name: Self.site)
        }
        #expect(throws: TailnetIdentity.Failure.noCertificate) { try TailnetIdentity(pem: "", name: Self.site) }
    }

    @Test func statusGivesTheNameAddressesAndWhetherTheTailnetIssuesCertificates() throws {
        let json = Data(
            #"""
            {"Version":"1.104.1","BackendState":"Running","Self":{"DNSName":"Studio.tail1234.ts.net.",
            "TailscaleIPs":["100.101.102.103","fd7a:115c:a1e0::1234"]},"CertDomains":["studio.tail1234.ts.net"],
            "Peer":{"x":{"DNSName":"other.tail1234.ts.net."}}}
            """#.utf8)
        let found = try TailscaleCommand.parseStatus(json)
        #expect(found.name == Self.site && found.issuesCertificates)
        #expect(found.addresses == [IPAddress("100.101.102.103")!, IPAddress("fd7a:115c:a1e0::1234")!])
        let noHTTPS = Data(
            #"{"BackendState":"Running","Self":{"DNSName":"studio.tail1234.ts.net.","TailscaleIPs":["100.1.2.3"]}}"#
                .utf8)
        #expect(try TailscaleCommand.parseStatus(noHTTPS).issuesCertificates == false)
        for refused in [
            #"{"BackendState":"Stopped","Self":{"DNSName":"studio.tail1234.ts.net.","TailscaleIPs":["100.1.2.3"]}}"#,
            #"{"BackendState":"Running","Self":{"DNSName":"studio.local.","TailscaleIPs":["100.1.2.3"]}}"#,
            #"{"BackendState":"Running","Self":{"DNSName":"studio.tail1234.ts.net.","TailscaleIPs":[]}}"#,
        ] {
            #expect(throws: TailnetProblem.notConnected) { try TailscaleCommand.parseStatus(Data(refused.utf8)) }
        }
        #expect(TailscaleCommand.candidates.first == "/Applications/Tailscale.app/Contents/MacOS/Tailscale")
    }

    @Test func onlyTailnetPeersToThisMacsTailnetAddressesPassBeforeTLS() {
        let addresses = [IPAddress("100.101.102.103")!]
        let filter = DevicePeerFilter(interfaces: ["bridge100"], ranges: [IPRange("192.168.64.0/24")!])
        func peer(_ remote: String, _ local: String, _ interface: String = "utun4") -> DevicePeer {
            DevicePeer(remote: IPAddress(remote)!, local: IPAddress(local)!, interface: interface)
        }
        #expect(BrowserListener.admits(peer("100.64.0.9", "100.101.102.103"), addresses: addresses, filter: filter))
        #expect(
            !BrowserListener.admits(peer("192.168.1.9", "100.101.102.103"), addresses: addresses, filter: filter))
        #expect(!BrowserListener.admits(peer("100.64.0.9", "192.168.1.2"), addresses: addresses, filter: filter))
        #expect(
            !BrowserListener.admits(
                peer("100.64.0.9", "100.101.102.103", "bridge100"), addresses: addresses, filter: filter))
    }

    // MARK: - Web Push

    // RFC 8291 the other way, as the browser opens it.
    static func open(_ body: Data, with key: P256.KeyAgreement.PrivateKey, auth: Data) throws -> Data {
        let salt = body.prefix(16)
        let idLength = Int(body[body.startIndex + 20])
        let sender = try P256.KeyAgreement.PublicKey(x963Representation: body.dropFirst(21).prefix(idLength))
        let shared = try key.sharedSecretFromKeyAgreement(with: sender)
        let info = Data("WebPush: info".utf8) + [0] + key.publicKey.x963Representation + sender.x963Representation
        let ikm = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: auth, sharedInfo: info, outputByteCount: 32)
        let cek = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: ikm, salt: salt, info: Data("Content-Encoding: aes128gcm".utf8) + [0],
            outputByteCount: 16)
        let nonce = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: ikm, salt: salt, info: Data("Content-Encoding: nonce".utf8) + [0], outputByteCount: 12)
        let record = body.dropFirst(21 + idLength)
        let box = try AES.GCM.SealedBox(
            nonce: AES.GCM.Nonce(data: nonce.withUnsafeBytes { Data($0) }), ciphertext: record.dropLast(16),
            tag: record.suffix(16))
        let padded = try AES.GCM.open(box, using: cek)
        #expect(padded.last == 0x02)
        return padded.dropLast()
    }

    @Test func aNewQuestionGoesToEveryBrowserWithNamesAndItsIdAlone() async throws {
        let browserKey = P256.KeyAgreement.PrivateKey()
        let auth = Data((0..<16).map { UInt8($0) })
        let subscription = try #require(
            PushSubscription(
                endpoint: "https://web.push.apple.com/QGuQ", p256dh: browserKey.publicKey.x963Representation,
                auth: auth, addedAt: .now))
        var passkey = WebAuthenticator().tailnetPasskey
        passkey.subscriptions = [subscription]
        func question(_ sequence: UInt64, path: String) -> ApprovalRequest {
            ApprovalRequest(
                sequence: sequence, client: AgentClient(key: "k", kind: .team, name: "agent"),
                session: .remote(RemoteSessionID()), subject: .hostFile(path: path, purpose: "installs"),
                createdAt: .now)
        }
        let waiting = question(1, path: "/Users/me/first.iso")
        let helper = FakePasskeyHelper()
        let questions = FakeRemoteDeviceHelper()
        questions.ask([waiting])
        let signer = FakePushSigner()
        let transport = FakePushTransport()
        let sender = WebPushSender(
            macName: "Studio", requests: questions, service: helper, signer: signer, transport: transport,
            wait: .milliseconds(50))
        await sender.follow([passkey], serving: Self.site)
        try await Task.sleep(for: .milliseconds(150))
        #expect(transport.posts.isEmpty, "a question shown before is not sent")

        let fresh = question(2, path: "/Users/me/secret-name.iso")
        questions.ask([fresh])
        try await eventually(timeout: .seconds(5)) { !transport.posts.isEmpty }
        await sender.stop()
        let post = try #require(transport.posts.first)
        #expect(transport.posts.count == 1)
        #expect(post.url.absoluteString == "https://web.push.apple.com/QGuQ")
        #expect(post.header("Content-Encoding") == "aes128gcm" && post.header("TTL") == "600")
        let authorization = try #require(post.header("Authorization"))
        let key = Base64URL.encode(try signer.publicKey())
        #expect(authorization.hasPrefix("vapid t=") && authorization.hasSuffix(", k=\(key)"))
        let payload = try Self.open(post.body, with: browserKey, auth: auth)
        let notice = try JSONSerialization.jsonObject(with: payload) as? [String: String]
        #expect(notice == ["mac": "Studio", "question": fresh.id.rawValue])
        #expect(!String(decoding: payload, as: UTF8.self).contains("secret-name"))
    }

    @Test func aSubscriptionThePushServiceSaysIsGoneIsRemoved() async throws {
        let subscription = try #require(
            PushSubscription(
                endpoint: "https://fcm.googleapis.com/fcm/send/x",
                p256dh: P256.KeyAgreement.PrivateKey().publicKey.x963Representation, auth: Data(count: 16),
                addedAt: .now))
        let helper = FakePasskeyHelper()
        let sender = WebPushSender(
            macName: "Studio", requests: FakeRemoteDeviceHelper(), service: helper, signer: FakePushSigner(),
            transport: FakePushTransport(status: 410))
        let passkey = WebAuthenticator().tailnetPasskey
        await sender.send(Data("{}".utf8), to: subscription, of: passkey.id, site: Self.site)
        #expect(helper.removed.map(\.1) == [subscription.id])
    }

    // MARK: - The service

    final class FakeListener: TailnetListening, Sendable {
        let closed = Mutex(false)
        let networks = Mutex<[IPRange]>([])

        func update(machineNetworks: [IPRange]) async {
            networks.withLock { $0 = machineNetworks }
        }

        func close() async {
            closed.withLock { $0 = true }
        }
    }

    @Test func theServiceAsksTailscaleOnlyWhileItIsOnAndSaysWhyItDoesntServe() async throws {
        let found = TailnetSelf(name: Self.site, addresses: [IPAddress("100.101.102.103")!], issuesCertificates: false)
        let source = FakeTailnetSource(found: .success(found), pem: .success(try Self.pem()))
        let helper = FakePasskeyHelper()
        let listeners = Mutex<[FakeListener]>([])
        let service = TailnetService(
            source: source, service: helper,
            listen: { _, _, _ in
                let listener = FakeListener()
                listeners.withLock { $0.append(listener) }
                return listener
            }, sessions: .testing(), push: nil, timing: TailnetService.Timing(retry: .milliseconds(20)))
        await service.follow(RemoteHelperState(sequence: 1, settings: RemoteSettings(local: true)))
        #expect(source.asks == 0)

        await service.follow(RemoteHelperState(sequence: 2, settings: RemoteSettings(tailnet: true)))
        try await eventually(timeout: .seconds(10)) { helper.reports.last == .failed(.httpsOff(Self.site)) }
        var serving = found
        serving.issuesCertificates = true
        source.set(found: .success(serving))
        try await eventually(timeout: .seconds(10)) { helper.reports.last == .serving(Self.site) }
        #expect(await service.name == Self.site)
        #expect(listeners.withLock { $0.count } == 1)

        await service.follow(
            RemoteHelperState(
                sequence: 3, settings: RemoteSettings(tailnet: true), machineNetworks: [IPRange("10.77.0.0/24")!]))
        #expect(listeners.withLock { $0[0].networks.withLock { $0 } } == [IPRange("10.77.0.0/24")!])

        await service.follow(RemoteHelperState(sequence: 4, settings: RemoteSettings()))
        #expect(listeners.withLock { $0[0].closed.withLock { $0 } })
        #expect(helper.reports.last == .off)
    }
}

extension SecKey {
    fileprivate func signs() throws -> Bool {
        var error: Unmanaged<CFError>?
        return SecKeyCreateSignature(self, .ecdsaSignatureMessageX962SHA256, Data("x".utf8) as CFData, &error) != nil
    }
}
