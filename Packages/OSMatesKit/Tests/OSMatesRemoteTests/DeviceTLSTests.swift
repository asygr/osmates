import CryptoKit
import Foundation
import Network
import OSMatesApplication
import OSMatesDomain
import OSMatesExpectations
import OSMatesMCP
import OSMatesTesting
import Security
import Synchronization
import Testing
import X509

@testable import OSMatesRemote

// Mutual TLS between two device keys in memory, over loopback (ADR-0151 points 2, 3 and 5).
@Suite(.timeLimit(.minutes(1))) struct DeviceTLSTests {
    // No keychain holds it.
    static func identity(notValidAfter: Date = .now.addingTimeInterval(86400)) throws -> DeviceIdentity {
        let key = P256.Signing.PrivateKey()
        let certificate = try DeviceKeychainTests.certificate(
            subject: KeychainIdentities.label, key: Certificate.PrivateKey(key), notValidAfter: notValidAfter)
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeyClass: kSecAttrKeyClassPrivate,
        ]
        let secret = try #require(
            SecKeyCreateWithData(key.x963Representation as CFData, attributes as CFDictionary, nil))
        return DeviceIdentity(
            identity: try #require(SecIdentityCreate(nil, certificate, secret)),
            spki: try #require(DeviceKey.spki(of: certificate)))
    }

    static func paired(_ identity: DeviceIdentity) -> PairedMac {
        PairedMac(
            id: RemoteDeviceID("mac-0123456789ab")!, name: "Laptop", fingerprint: identity.fingerprint, pairedAt: .now)
    }

    let studio: DeviceIdentity
    let laptop: DeviceIdentity
    let service: FakeRemoteDeviceHelper

    init() throws {
        studio = try Self.identity()
        laptop = try Self.identity()
        service = FakeRemoteDeviceHelper(paired: [Self.paired(laptop)])
    }

    func listen(paired: [PairedMac]? = nil, pairingUntil: Date? = nil) async throws -> DeviceListener {
        let host = DeviceHost(
            name: "Studio", spki: studio.spki, service: service, requests: service,
            sessions: DeviceMCPSessions(
                opener: FakeRemoteSessionOpener(profile: .full),
                makeServer: MCPEndpoint.sessionServer(
                    version: "1.0", recognizer: FakeTextRecognizer(), macName: "Studio")),
            trust: DeviceTrust(), machinesEvery: .milliseconds(20), questionsWait: .milliseconds(50))
        return try await DeviceListener(
            port: 0, security: .tls(studio), host: host, advertises: false,
            state: RemoteHelperState(
                sequence: 1, settings: RemoteSettings(network: true), paired: paired ?? [Self.paired(laptop)],
                pairingUntil: pairingUntil))
    }

    func dial(
        _ listener: DeviceListener, as identity: DeviceIdentity, pin: DeviceFingerprint?, _ route: RemoteDialRoute
    ) async throws -> Dialed {
        // The connection ends with its dialer.
        let dialer = DeviceDialer(security: .tls(identity), limit: .seconds(5))
        let connection = try await dialer.connect(
            RemoteDial(address: "127.0.0.1:\(listener.port)", pin: pin, mac: nil, route: route))
        return Dialed(dialer: dialer, connection: connection, reader: StreamReader(connection.channel))
    }

    struct Dialed {
        let dialer: DeviceDialer
        let connection: DeviceConnection
        let reader: StreamReader
    }

    // What a client with these options reads after a plain request, up to its connection's end; nil when TLS stopped it.
    static func answer(_ port: Int, _ options: NWProtocolTLS.Options) async -> String? {
        let connection = NWConnection(
            host: "127.0.0.1", port: NWEndpoint.Port(rawValue: UInt16(port)) ?? .any,
            using: NWParameters(tls: options, tcp: NWProtocolTCP.Options()))
        let (ended, end) = AsyncStream.makeStream(of: Data.self)
        let refused = Mutex(false)
        connection.stateUpdateHandler = { state in
            switch state {
            case .failed(.tls), .waiting(.tls):
                refused.withLock { $0 = true }
                end.finish()
            case .failed, .waiting, .cancelled: end.finish()
            default: break
            }
        }
        @Sendable func read() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, isComplete, error in
                if let data { end.yield(data) }
                if case .tls = error { refused.withLock { $0 = true } }
                if isComplete || error != nil { end.finish() } else { read() }
            }
        }
        connection.start(queue: .global())
        connection.send(
            content: Data("GET / HTTP/1.1\r\nHost: studio\r\n\r\n".utf8), completion: .contentProcessed { _ in })
        read()
        var text = Data()
        for await data in ended { text.append(data) }
        connection.cancel()
        return refused.withLock { $0 } ? nil : String(decoding: text, as: UTF8.self)
    }

    @Test func aPairedKeyConnectsAndEachSideSeesTheOthersKey() async throws {
        let listener = try await listen()
        let events = try await dial(listener, as: laptop, pin: studio.fingerprint, .events)
        #expect(events.connection.hostSPKI == studio.spki)
        let opening = try #require(await events.reader.next())
        #expect(try DeviceFrames.event(opening) == .opened(host: "Studio"))
        #expect(service.connections.first?.0 == Self.paired(laptop).id, "known by its certificate's key")
        await events.connection.channel.close(.normal)
        await listener.close()
    }

    @Test func anUnknownKeyEndsInTheHandshakeUnlessAPairingWindowIsOpen() async throws {
        let stranger = try Self.identity()
        let listener = try await listen()
        await #expect(throws: (any Error).self) {
            _ = try await dial(listener, as: stranger, pin: studio.fingerprint, .pair)
        }
        listener.update(
            RemoteHelperState(
                sequence: 2, settings: RemoteSettings(network: true), pairingUntil: .now.addingTimeInterval(300)))
        let pairing = try await dial(listener, as: stranger, pin: nil, .pair)
        #expect(pairing.connection.hostSPKI == studio.spki)
        await pairing.connection.channel.send(
            DeviceFrames.encode(PairingMessage.hello(name: "Laptop", commitment: PairingNonce.make().commitment)))
        let answer = try DeviceFrames.pairing(try #require(await pairing.reader.next()))
        guard case .nonce = answer else {
            Issue.record("no nonce but \(answer)")
            return
        }

        // The window closed: the connection of a key that didn't pair goes, and the next stops in the handshake.
        listener.update(RemoteHelperState(sequence: 3, settings: RemoteSettings(network: true)))
        while let frame = await pairing.reader.next() {
            #expect(try DeviceFrames.pairing(frame) != answer)
        }
        await #expect(throws: (any Error).self) {
            _ = try await dial(listener, as: stranger, pin: studio.fingerprint, .pair)
        }
        await listener.close()
    }

    @Test func aClientStopsAtAHostWithAnotherKeyThanThePinnedOne() async throws {
        let listener = try await listen()
        let pinned = DeviceTLS.client(laptop, pin: studio.fingerprint) { _ in }
        #expect(await Self.answer(listener.port, pinned)?.hasPrefix("HTTP/1.1 404") == true)
        let other = DeviceTLS.client(laptop, pin: laptop.fingerprint) { _ in }
        #expect(await Self.answer(listener.port, other) == nil)
        await listener.close()
    }

    @Test func aDialSaysThatTheHostsKeyChanged() async throws {
        let listener = try await listen()
        await #expect(throws: DeviceDialFailure.keyChanged) {
            _ = try await dial(listener, as: laptop, pin: laptop.fingerprint, .events)
        }
        await listener.close()
    }

    // Another program on the port, not a host with a new key.
    @Test func aDialToAPortWithoutTLSIsUnreachable() async throws {
        let server = try LoopbackPeer.listening()
        let dialer = DeviceDialer(security: .tls(laptop), limit: .seconds(5))
        async let dialed = dialer.connect(
            RemoteDial(address: "127.0.0.1:\(server.port)", pin: studio.fingerprint, mac: nil, route: .events))
        let program = try await server.accept()
        _ = try await program.read()
        try await program.send("HTTP/1.1 400 Bad Request\r\nConnection: close\r\n\r\n")
        do {
            _ = try await dialed
            Issue.record("a program without TLS connected")
        } catch let failure as DeviceDialFailure {
            guard case .unreachable = failure else {
                Issue.record("\(failure)")
                return
            }
        }
    }

    @Test func aClientWithoutACertificateOrTLS13GetsNoAnswer() async throws {
        let listener = try await listen(pairingUntil: .now.addingTimeInterval(300))
        let device = DeviceTLS.client(laptop, pin: nil) { _ in }
        #expect(await Self.answer(listener.port, device)?.hasPrefix("HTTP/1.1 404") == true)

        let older = DeviceTLS.client(laptop, pin: nil) { _ in }
        sec_protocol_options_set_min_tls_protocol_version(older.securityProtocolOptions, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(older.securityProtocolOptions, .TLSv12)
        #expect(await Self.answer(listener.port, older)?.isEmpty != false)

        let unnamed = NWProtocolTLS.Options()
        sec_protocol_options_set_verify_block(
            unnamed.securityProtocolOptions, { _, _, complete in complete(true) }, .global())
        #expect(await Self.answer(listener.port, unnamed)?.isEmpty != false)
        await listener.close()
    }

    @Test func onlyASelfSignedP256KeyWithinItsDatesIsADevices() throws {
        let label = KeychainIdentities.label
        let made = try DeviceKeychainTests.certificate(subject: label, key: DeviceKeychainTests.p256())
        let refused = [
            try DeviceKeychainTests.certificate(
                subject: label, key: DeviceKeychainTests.p256(), notValidAfter: .now.addingTimeInterval(-60)),
            try DeviceKeychainTests.certificate(
                subject: label, key: DeviceKeychainTests.p256(), notValidAfter: .now.addingTimeInterval(3 * 86400)),
            try DeviceKeychainTests.certificate(
                subject: label, key: Certificate.PrivateKey(P384.Signing.PrivateKey())),
            try DeviceKeychainTests.certificate(
                subject: label, issuer: "Some CA", key: DeviceKeychainTests.p256(), signer: DeviceKeychainTests.p256()),
            try DeviceKeychainTests.certificate(
                subject: label, key: DeviceKeychainTests.p256(), signer: DeviceKeychainTests.p256()),
        ]
        let trust = DeviceTrust()
        #expect(!trust.admits(made), "no window and not paired")
        trust.update(paired: [], pairingUntil: .now.addingTimeInterval(300))
        #expect(trust.admits(made))
        for (index, certificate) in refused.enumerated() {
            #expect(!trust.admits(certificate), "\(index)")
        }
        trust.update(paired: [], pairingUntil: .now.addingTimeInterval(-1))
        #expect(!trust.admits(made))
        let spki = try #require(DeviceKey.spki(of: made))
        trust.update(
            paired: [PairedMac(name: "Laptop", fingerprint: DeviceFingerprint(spki: spki), pairedAt: .now)],
            pairingUntil: nil)
        #expect(trust.admits(made))
    }
}
