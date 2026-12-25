import Foundation
import OSMatesDomain
import Synchronization

// The Macs this one is a device of. osmates-remoted holds the key it connects with, and dials for osmatesd.
public actor KnownMacs {
    public typealias Dialer =
        @Sendable (RemoteDial, _ within: Duration) async throws -> (outcome: RemoteDialOutcome, socket: FileHandle?)

    public struct Timing: Sendable {
        // How often a wait for a change looks again.
        public var poll: Duration
        // A Mac that answers at all does so within this.
        public var dial: Duration
        // How long one question about an arrival waits for something new.
        public var arrival: Duration
        // How long a list of the Macs to send to waits for each.
        public var target: Duration

        public init(
            poll: Duration = .milliseconds(100), dial: Duration = .seconds(30), arrival: Duration = .seconds(20),
            target: Duration = .seconds(6)
        ) {
            self.poll = poll
            self.dial = dial
            self.arrival = arrival
            self.target = target
        }
    }

    private let store: any KnownMacStore
    private let maker: any MacDeviceKeyMaker
    private let model: String
    private let timing: Timing
    private let dialer = Mutex<Dialer?>(nil)
    private var loaded: KnownMacBook?
    private let revisions = Mutex<UInt64>(1)

    public init(store: any KnownMacStore, maker: any MacDeviceKeyMaker, model: String, timing: Timing = Timing()) {
        self.store = store
        self.maker = maker
        self.model = model
        self.timing = timing
    }

    public nonisolated func dial(with dialer: @escaping Dialer) {
        self.dialer.withLock { $0 = dialer }
    }

    private func book() throws -> KnownMacBook {
        if let loaded { return loaded }
        do {
            let book = try store.knownMacs()
            loaded = book
            return book
        } catch {
            throw ServiceError.storageFailed("The Macs this one connects to cannot be read: \(error)")
        }
    }

    // Read before the Macs it stands for, so that a change in between is only told twice.
    nonisolated var revision: UInt64 { revisions.withLock { $0 } }

    func macs() throws -> [KnownMac] { try book().macs }

    private func change(_ body: (inout KnownMacBook) -> Void) throws {
        let old = try book()
        var changed = old
        body(&changed)
        guard changed != old else { return }
        do {
            try store.save(changed)
        } catch {
            throw ServiceError.storageFailed("The Macs this one connects to cannot be saved: \(error)")
        }
        loaded = changed
        revisions.withLock { $0 += 1 }
    }

    private func find(_ name: String) throws -> KnownMac {
        do {
            return try book().find(name)
        } catch let problem as RemoteDeviceProblem {
            throw ServiceError.invalidInput(FailureReason(problem))
        }
    }

    // This Mac has a new TLS key, which none of them knows.
    func removeAll() throws -> [DeviceReference] {
        let gone = try book().macs
        try change { $0 = KnownMacBook() }
        return gone.map(\.reference)
    }

    // MARK: - Connections

    // `client` is the program above `osmates mcp --mac`, which osmatesd found (ADR-0279).
    public func connect(_ asked: KnownMacRequest.Dial, client: AgentClient?) async throws -> (
        mac: DeviceReference?, socket: FileHandle
    ) {
        let dial: KnownMacDial
        switch asked {
        case .pair(let typed):
            let address: DeviceAddress
            do {
                address = try DeviceAddress(typed)
            } catch {
                throw ServiceError.invalidInput(FailureReason(error))
            }
            dial = .pair(address: address.description, try pairingKeys().publicKeys, model: model)
        case .requests(let mac): dial = .requests(try find(mac))
        case .screen(let mac, let path):
            guard path.hasPrefix("/v1/"), path.utf8.count <= KnownMacDial.longestPath else {
                throw ServiceError.invalidInput("That isn't a screen's path.")
            }
            dial = .screen(try find(mac), path: path)
        case .agent(let mac):
            let known = try find(mac)
            guard let client else {
                throw ServiceError.notPermitted(
                    PermissionDenial(operation: "an agent's session on another Mac", reason: .unidentifiedClient))
            }
            dial = .agent(known, DeviceMCPHello(client: client, profile: .readOnly))
        }
        let (outcome, socket) = try await self.dial(dial, within: timing.dial)
        guard case .connected = outcome, let socket else {
            throw ServiceError.remoteUnavailable("osmates-remoted handed over no socket")
        }
        return (dial.mac?.reference, socket)
    }

    private func dial(
        _ dial: KnownMacDial, within limit: Duration
    ) async throws -> (outcome: RemoteDialOutcome, socket: FileHandle?) {
        guard let dialer = dialer.withLock({ $0 }) else {
            throw ServiceError.remoteUnavailable("this osmatesd connects to no other Mac")
        }
        let answer = try await dialer(RemoteDial(to: dial), limit)
        switch answer.outcome {
        case .connected, .answered: return answer
        case .failed(let reason): throw ServiceError.remoteUnavailable(reason)
        case .keyRefused(let problem):
            throw ServiceError.remoteUnavailable(.remote(.deviceKey(problem)))
        }
    }

    private func ask(_ ask: ArrivalAsk, of mac: KnownMac, within limit: Duration) async throws -> ArrivalAnswer {
        do {
            guard case .answered(let answer) = try await dial(.arrival(mac, ask), within: limit).outcome else {
                throw ServiceError.remoteUnavailable("osmates-remoted didn't answer")
            }
            if case .failed(let explanation) = answer { throw ServiceFailure(explanation: explanation) }
            return answer
        } catch let error as ServiceError {
            // No connection, which may come back.
            var explanation = Explanation(error)
            explanation.kind = .temporary
            throw ServiceFailure(explanation: explanation)
        }
    }
}

extension KnownMacs: KnownMacService {
    public func knownMacs(after known: UInt64?, waiting wait: Duration) async throws -> KnownMacList {
        let deadline = ContinuousClock.now + wait
        while let known, revision == known, ContinuousClock.now < deadline {
            try await Task.sleep(for: timing.poll)
        }
        return KnownMacList(sequence: revision, macs: try book().macs)
    }

    public func addKnownMac(_ mac: KnownMac) async throws {
        guard mac.isKeepable else { throw ServiceError.invalidInput("That isn't a Mac this one can keep.") }
        try change { $0.add(mac) }
    }

    public func updateKnownMac(_ mac: KnownMac) async throws {
        guard mac.isKeepable else { throw ServiceError.invalidInput("That isn't a Mac this one can keep.") }
        guard try book().macs.contains(where: { $0.id == mac.id }) else {
            throw ServiceError.invalidInput(FailureReason(RemoteDeviceProblem.noSuchMac(mac.name)))
        }
        try change { _ = $0.update(mac) }
    }

    public func forgetKnownMac(_ name: String) async throws -> DeviceReference {
        let mac = try find(name)
        try change { $0.remove(mac.id) }
        return mac.reference
    }

    public func macDeviceKeys() async throws -> MacDeviceKeys {
        do {
            if let kept = try store.deviceKeys() { return kept }
        } catch {
            throw Self.unusable(error)
        }
        throw ServiceError.remoteUnavailable("this Mac is paired with no other")
    }

    // Made for the first Mac. A password set later brings the confirmation key with the next pairing.
    private func pairingKeys() throws -> MacDeviceKeys {
        do {
            let kept = try store.deviceKeys()
            if let kept, kept.confirmation != nil { return kept }
            let made = MacDeviceKeys(
                answer: try kept?.answer ?? maker.makeAnswerKey(), confirmation: try maker.makeConfirmationKey())
            if made != kept { try store.save(made) }
            return made
        } catch {
            throw Self.unusable(error)
        }
    }

    private static func unusable(_ error: any Error) -> ServiceError {
        .remoteUnavailable("this Mac's keys to answer other Macs with don't work: \(error)")
    }
}

extension KnownMacs: OtherMacs {
    public func isAny() -> Bool { (try? book().macs.isEmpty) == false }

    public func targets() async throws -> [ServedMoveTarget] {
        let macs = try book().macs
        return await withTaskGroup(of: (Int, ServedMoveTarget).self) { group in
            for (index, mac) in macs.enumerated() {
                group.addTask { (index, await self.target(mac)) }
            }
            var targets: [(Int, ServedMoveTarget)] = []
            for await target in group { targets.append(target) }
            return targets.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    private func target(_ mac: KnownMac) async -> ServedMoveTarget {
        var target = ServedMoveTarget(mac: mac.id.rawValue, name: mac.name)
        do {
            guard try await ask(.isOpen, of: mac, within: timing.target) != .open else { return target }
            target.problem = ServedProblem(
                .arrivalsOff, "“\(mac.name)” takes no machines from this Mac.",
                detail: "Allow them there, in Settings > Remote.")
        } catch {
            target.problem = ServedProblem(
                .moveUnavailable, "“\(mac.name)” can’t be reached.", detail: Explanation(error).description,
                kind: .temporary)
        }
        return target
    }

    public func ask(_ mac: String, toTake arrival: MachineArrival, key: UUID) async throws -> String {
        let answer = try await ask(.take(arrival, key: key), of: try find(mac), within: timing.dial)
        guard case .job(let job) = answer else { throw Self.noAnswer }
        return job
    }

    public func arrival(_ job: String, on mac: String) async throws -> ArrivalState {
        let answer = try await ask(
            .job(job, wait: timing.arrival), of: try find(mac), within: timing.arrival + timing.dial)
        switch answer {
        case .running(let progress): return .running(progress)
        case .taken: return .taken
        case .forgotten: return .forgotten
        case .failed(let problem): return .failed(problem)
        case .open, .closed, .job: throw Self.noAnswer
        }
    }

    private static let noAnswer = ServiceFailure(
        explanation: Explanation(problem: "The other Mac didn’t say how the machine arrives.", kind: .temporary))
}
