import CryptoKit
import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesMobileApplication
import OSMatesMobileClient
import OSMatesMobileDevice
import OSMatesMobileDomain
import OSMatesRemoteProtocol

extension MacRelay {
    // Asks the Mac at the address, says the digits, then what the person there answered. The app's socket ending takes
    // the question away.
    public func pair(
        at address: MacAddress, as device: DeviceDescription, showing keys: MacDevicePublicKeys,
        over app: any LineChannel
    ) async {
        defer { app.close() }
        let conversation: any PairingConversation
        do throws(PairingFailure) {
            guard let answer = try? P256.Signing.PublicKey(x963Representation: keys.answer) else {
                throw .mac(.keys(.unavailable))
            }
            let shown = DeviceKeySet(
                tls: identity, answer: answer, sealing: nil,
                confirmation: keys.confirmation.flatMap { try? P256.Signing.PublicKey(x963Representation: $0) })
            conversation = try await PairingClient(keys: ShownKeys(set: shown), agent: agent).ask(
                .address(address), as: device, isFirst: true)
        } catch {
            await app.send(RelayLine.encode(PairingRelay.failed(error)))
            return
        }
        defer { conversation.close() }
        await app.send(RelayLine.encode(PairingRelay.digits(conversation.digits)))
        let answer = Task { () -> PairingRelay in
            do throws(PairingFailure) { return .allowed(try await conversation.allowed()) } catch {
                return .failed(error)
            }
        }
        let left = Task {
            for await _ in app.lines {}
            guard !Task.isCancelled else { return }
            // First, as the end of `answer` closes the connection.
            await conversation.cancel()
            answer.cancel()
        }
        await app.send(RelayLine.encode(await answer.value))
        left.cancel()
        await left.value
    }
}

// The public halves are all a pairing shows. What signs is with the app.
private struct ShownKeys: OSMatesMobileDevice.DeviceKeys {
    var set: DeviceKeySet

    func tls() async throws(KeyFailure) -> TLSIdentity { set.tls }
    func confirmationKey() async throws(KeyFailure) -> SigningKey? { nil }
    func answerKey() async throws(KeyFailure) -> SigningKey { throw .unavailable }
    func sealingKey() async throws(KeyFailure) -> any SealingKey { throw .unavailable }
    func terminalKey() async throws(KeyFailure) -> TerminalKey { throw .unavailable }
    func forPairing(isFirst: Bool) async throws(KeyFailure) -> DeviceKeySet { set }
}

// The app's and the command line's end.
public struct RelayedPairing: PairingService {
    private let macs: any KnownMacConnector
    private let lines: RelayLines

    public init(macs: any KnownMacConnector, lines: @escaping RelayLines) {
        self.macs = macs
        self.lines = lines
    }

    // Macs show no code to each other.
    public func code(in text: String) throws(PairingFailure) -> ScannedCode { throw .notAPairingCode }

    public func ask(
        _ target: PairingTarget, as device: DeviceDescription, isFirst: Bool
    ) async throws(PairingFailure) -> any PairingConversation {
        guard case .address(let address) = target else { throw .notAnAddress }
        return try await ask(
            address.host.contains(":") || address.port != MacAddress.defaultPort
                ? address.text : address.host)
    }

    // By a name or an address, or as Bonjour announces the Mac.
    public func ask(_ address: String) async throws(PairingFailure) -> any PairingConversation {
        let channel: any LineChannel
        do { channel = lines(try await macs.connect(.pair(address: address)), RelayLine.longestReply) } catch {
            throw .mac(MacFailure(error))
        }
        var replies = channel.lines.makeAsyncIterator()
        switch await replies.next().flatMap({ RelayLine.decode(PairingRelay.self, $0) }) {
        case .digits(let digits): return Conversation(digits: digits, channel: channel)
        case .failed(let failure):
            channel.close()
            throw failure
        case .allowed, nil:
            channel.close()
            throw .mac(.unreachable)
        }
    }

    private struct Conversation: PairingConversation {
        let digits: String
        let channel: any LineChannel

        func allowed() async throws(PairingFailure) -> OSMatesMobileDomain.PairedMac {
            var replies = channel.lines.makeAsyncIterator()
            switch await replies.next().flatMap({ RelayLine.decode(PairingRelay.self, $0) }) {
            case .allowed(let mac): return mac
            case .failed(let failure): throw failure
            case .digits, nil: throw .expired
            }
        }

        func cancel() async { channel.close() }
        func close() { channel.close() }
    }
}
