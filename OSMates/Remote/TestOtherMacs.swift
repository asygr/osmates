#if DEBUG
    import CryptoKit
    import Foundation
    import OSMatesApplication
    import OSMatesDomain

    // Other Macs without a second Mac: a Debug app whose default TestOtherMacs is one of these shows it in the library,
    // in Connect to a Mac…, in Pair a Mac… and in Settings > Remote.
    nonisolated enum TestOtherMacs: String {
        case reached, question, unreachable, empty
        // Connect to a Mac… ends so.
        case refused, waiting
        // In Settings > Remote a Mac that uses this one may send machines, and Pair a Mac… shows its question.
        case sends

        static var named: TestOtherMacs? {
            UserDefaults.standard.string(forKey: "TestOtherMacs").flatMap(TestOtherMacs.init)
        }

        private static let linux = VirtualMachineID("7a1c9c5e-31f8-4a83-9a3a-0c1c3bb0e001") ?? VirtualMachineID()
        private static let windows = VirtualMachineID("7a1c9c5e-31f8-4a83-9a3a-0c1c3bb0e002") ?? VirtualMachineID()
        private static let id =
            RemoteDeviceID("3Qm0bV5cYw7nJrT1kXhE9uLsA2dPfGz8oHiKjRtNe4M") ?? RemoteDeviceID()

        fileprivate var mac: OtherMac {
            let agent = ControlSummary(holder: "“Claude Code”", name: "Claude Code", isPaused: false)
            let machines = [
                RemoteMachine(id: Self.linux, name: "ubuntu", state: .running, system: .linux, control: agent),
                RemoteMachine(id: Self.windows, name: "win11", state: .stopped, system: .windows),
            ]
            return OtherMac(
                id: Self.id, name: "Mac Studio", isReachable: self != .unreachable,
                machines: self == .empty ? [] : machines,
                problem: self == .unreachable
                    ? Explanation(.reason(.remote(.otherMac(.unreachable, name: "Mac Studio")))) : nil,
                questions: self == .question ? [question] : [])
        }

        private var question: ApprovalRequest {
            ApprovalRequest(
                id: ApprovalID(), sequence: 1,
                client: AgentClient(key: "", kind: .team, name: "claude-code", organization: "Anthropic PBC"),
                session: .remote(RemoteSessionID()),
                subject: .deleteMachine(machine: Self.windows, name: "win11", snapshots: 3), createdAt: .now)
        }
    }

    nonisolated extension TestOtherMacs: OtherMacsFeed {
        func macs() -> AsyncStream<[OtherMac]> {
            AsyncStream { $0.yield([mac]) }
        }

        func answer(_ question: ApprovalID, on mac: RemoteDeviceID, with answer: ApprovalAnswer) async throws {
            throw ServiceError.remoteUnavailable("this Mac is the debug build's")
        }
        func control(_ change: PersonControl, of machine: VirtualMachineID, on mac: RemoteDeviceID) async throws {}
        func sessionUndo(of machine: VirtualMachineID, on mac: RemoteDeviceID) async throws -> RemoteSessionUndo? {
            nil
        }
        func undoSession(
            of machine: VirtualMachineID, on mac: RemoteDeviceID, expecting snapshot: UUID
        ) async throws -> Bool { true }
        func signIn(
            _ machine: VirtualMachineID, on mac: RemoteDeviceID, locked: Bool
        ) async throws -> Verification.Status { .verified }
        func power(_ action: RemoteMachinePower, of machine: VirtualMachineID, on mac: RemoteDeviceID) async throws {}
    }

    nonisolated extension TestOtherMacs: OtherMacPairing {
        func ask(_ address: String) async throws -> any OtherMacConversation {
            if self == .unreachable { throw ServiceError.remoteUnavailable("this Mac can't reach \(address)") }
            return Conversation(end: self)
        }

        private struct Conversation: OtherMacConversation {
            let end: TestOtherMacs
            let digits = "482913"

            func finish() async throws -> DeviceReference {
                switch end {
                case .waiting:
                    try await Task.sleep(for: .seconds(3600))
                    throw CancellationError()
                case .refused: throw ServiceError.remoteUnavailable("the other Mac chose Don't Allow")
                default:
                    return DeviceReference(
                        id: end.mac.id, name: end.mac.name, fingerprint: DeviceFingerprint(spki: Data("studio".utf8)))
                }
            }

            func cancel() async {}
        }
    }

    nonisolated extension TestOtherMacs: KnownMacService {
        private var known: KnownMac {
            KnownMac(
                id: mac.id, deviceID: mac.id, name: mac.name, fingerprint: DeviceFingerprint(spki: Data("studio".utf8)),
                signingKey: Data(), sealingKey: Data(),
                addresses: [KnownMacAddress(host: "mac-studio.local", port: 7331, kind: .localName)], pairedAt: .now)
        }

        func knownMacs(after sequence: UInt64?, waiting wait: Duration) async throws -> KnownMacList {
            if sequence != nil { try await Task.sleep(for: wait) }
            return KnownMacList(sequence: 1, macs: self == .empty ? [] : [known])
        }

        func addKnownMac(_ mac: KnownMac) async throws {}
        func updateKnownMac(_ mac: KnownMac) async throws {}
        func forgetKnownMac(_ name: String) async throws -> DeviceReference { known.reference }
        func macDeviceKeys() async throws -> MacDeviceKeys {
            throw ServiceError.remoteUnavailable("this Mac is the debug build's")
        }
    }

    nonisolated extension TestOtherMacs: PairedDeviceService {
        private static let storeName = "5d41402abc4b2a76b9719d911017c592"
        private static let key = P256.Signing.PrivateKey().publicKey

        private var user: PairedDevice {
            let key = DeviceTLSKey(Self.key)
            var user = PairedDevice(
                id: key.id, name: "MacBook Pro", kind: .mac, model: "Mac17,2", fingerprint: key.fingerprint,
                keys: PairedDeviceKeys(answer: JWK(Self.key)), pairedAt: .now.addingTimeInterval(-86_400))
            user.sendsAs = self == .sends ? Self.storeName : nil
            return user
        }

        func pairedDevicesStatus(
            after sequence: UInt64?, waiting wait: Duration
        ) async throws -> PairedDevicesStatus {
            if sequence != nil { try await Task.sleep(for: .seconds(3600)) }
            return PairedDevicesStatus(sequence: 1, isServed: true, devices: self == .empty ? [] : [user])
        }

        func openDeviceWindow(_ method: DevicePairingMethod) async throws -> PairedDevicesStatus {
            let end = Date.now.addingTimeInterval(300)
            let address = ReachableAddress(host: "mac-mini.local", port: 7331, kind: .localName)
            let question = PairedDevicesStatus.Question(
                id: UUID(), name: "MacBook Pro", kind: .mac, model: "Mac17,2", address: "192.168.1.30",
                digits: "482913",
                expiresAt: end)
            return PairedDevicesStatus(
                sequence: 2, isServed: true, devices: self == .empty ? [] : [user],
                window: .init(method: method, expiresAt: end, link: nil, addresses: [address], attemptsLeft: 3),
                question: self == .sends ? question : nil)
        }

        func closeDeviceWindow() async throws {}
        func answerDevicePairing(_ id: UUID, allow: Bool) async throws -> DevicePairingAnswer {
            throw ServiceError.remoteUnavailable("this Mac is the debug build's")
        }
        func removePairedDevice(_ id: RemoteDeviceID) async throws -> DeviceReference { user.reference }
        func allowArrivals(from device: RemoteDeviceID, as mac: String?) async throws {}
    }

    // One store, which this Mac and the other use.
    nonisolated extension TestOtherMacs: RoamingService {
        func roaming(_ request: RoamingRequest) async throws -> RoamingReply {
            let store = "home"
            let fingerprint = DeviceFingerprint(spki: Data(store.utf8))
            switch request {
            case .stores:
                guard let endpoint = URL(string: "https://s3.example.com") else { return .stores([]) }
                return .stores([
                    RoamingStoreSummary(
                        name: store, location: try .init(endpoint: endpoint, region: "auto", bucket: "machines"),
                        fingerprint: fingerprint, roster: 2, joined: true)
                ])
            case .devices:
                let names = ["this": "Mac mini", Self.storeName: "MacBook Pro"]
                return .devices([
                    RoamingDevices(
                        store: store, fingerprint: fingerprint, roster: 2, thisMac: "this",
                        macs: names.sorted { $0.value < $1.value }.map { id, name in
                            RoamingDevice(
                                device: id, name: name, fingerprint: DeviceFingerprint(spki: Data(id.utf8)),
                                keyKind: .secureEnclave)
                        }, requests: [])
                ])
            default: throw ServiceError.remoteUnavailable("this Mac is the debug build's")
            }
        }
    }
#endif
