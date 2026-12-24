import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesMobileApplication
import OSMatesMobileClient
import OSMatesMobileDomain
import OSMatesMobileQuestions
import OSMatesRemoteProtocol
import OSMatesScreenViewer

// Everything the app does with other Macs over their remote API (ADR-0279).
public final class OtherMacsClient: Sendable {
    public typealias Service = KnownMacService & KnownMacConnector

    public let feed: LibraryFeed
    public let pairing: any OtherMacPairing
    private let library: MacLibrary
    private let service: any Service

    public init(
        service: any Service, agent: UserAgent, reasons: LibraryFeed.Reasons, reason: String,
        lines: @escaping RelayLines, screen: @escaping @Sendable (FileHandle) -> any ViewChannel
    ) {
        let keys = MacEnclaveKeys(macs: service, reason: reason)
        library = MacLibrary(
            store: KeptMacs(service),
            connector: RelayConnector(macs: service, keys: keys, agent: agent, lines: lines, screen: screen),
            paths: PathMonitor())
        feed = LibraryFeed(library: library, signer: AnswerSigner(keys: keys), reasons: reasons)
        pairing = KeptPairing(pairing: RelayedPairing(macs: service, lines: lines), service: service)
        self.service = service
    }

    // For the app's life. The command line pairs and forgets Macs too.
    public func follow() async {
        var sequence: UInt64?
        while !Task.isCancelled {
            do {
                let list = try await service.knownMacs(after: sequence, waiting: .seconds(25))
                if sequence == nil {
                    await library.start()
                } else if list.sequence != sequence {
                    await library.reload()
                }
                sequence = list.sequence
            } catch {
                guard (try? await Task.sleep(for: .seconds(5))) != nil else { return }
            }
        }
    }

    public func forget(_ mac: RemoteDeviceID) async throws { _ = try await service.forgetKnownMac(mac.rawValue) }

    @MainActor public func screen(
        of machine: VirtualMachineID, on mac: RemoteDeviceID, in renderer: any ScreenRendering
    ) -> ScreenViewer {
        ScreenViewer(renderer: renderer, sound: SoundPlayer()) {
            [library] () async throws(ScreenViewer.OpenFailure) in
            do throws(MacFailure) {
                return try await library.read(mac.rawValue) { link throws(MacFailure) in
                    try await link.openScreen(of: machine.description)
                }
            } catch {
                throw error.isWorthAnotherTry ? .passing : .final
            }
        }
    }
}

private struct KeptPairing: OtherMacPairing {
    let pairing: RelayedPairing
    let service: any KnownMacService

    func ask(_ address: String) async throws -> any OtherMacConversation {
        do throws(PairingFailure) {
            return Conversation(asked: try await pairing.ask(address), service: service, address: address)
        } catch {
            throw ServiceError.remoteUnavailable(error.reason(address))
        }
    }

    private struct Conversation: OtherMacConversation {
        let asked: any PairingConversation
        let service: any KnownMacService
        let address: String

        var digits: String { asked.digits }

        func finish() async throws -> DeviceReference {
            defer { asked.close() }
            let paired: OSMatesMobileDomain.PairedMac
            do throws(PairingFailure) { paired = try await asked.allowed() } catch {
                throw ServiceError.remoteUnavailable(error.reason(address))
            }
            guard let mac = KnownMac(paired) else {
                throw ServiceError.remoteUnavailable(PairingFailure.notSaved.reason(address))
            }
            try await service.addKnownMac(mac)
            return mac.reference
        }

        func cancel() async {
            await asked.cancel()
            asked.close()
        }
    }
}

extension PairingFailure {
    // Why, for the person at this Mac.
    public func reason(_ mac: String) -> String {
        switch self {
        case .refused: "the other Mac chose Don't Allow"
        case .expired: "the pairing ended before the other Mac answered"
        case .closed: "pairing isn't open there; choose Pair a Mac on it, in Settings > Remote"
        case .busy: "it is pairing with another device; try again in a moment"
        case .otherDigits: "the numbers were not the same"
        case .notSaved: "OSMates couldn't keep the pairing"
        case .notAnAddress: "that isn't a name or an address"
        case .notAPairingCode, .codeOutOfDate: "the code doesn't work any more"
        case .mac(let failure): failure.reason(mac)
        }
    }
}
