import CryptoKit
import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesTesting
import Synchronization
import Testing

@testable import OSMatesImages

// Random runs over three Macs and two machines, one for each seed: checkpoints, approvals, removals, parks, moves
// forced or not, enables and disables on any Mac with a copy, a status, a store's removal, a bundle that a backup puts
// back, a removed Mac's deletions with the store's credential and the forks they lead to, joins with the recovery key,
// and a stop at any request of any of them. In some steps someone with the store's credential puts any object at one's
// place, an older pointer among them, or deletes one, and in some up to three of these run at once, the seed choosing
// whose request the store takes next and whose answer comes. After every step each Mac of the roster a checkpoint went
// out under opens it, no Mac outside that roster holds its key, and no Mac's key of an epoch changes; no request but a
// forced move made older disks the machine's, or lost its newest; and every disk is whole, and the checkpoint's where
// its index has no mark. Each run marks the chunks it changes as the engine does, and every second checkpoint those
// marks narrow compares them with every chunk read.
// Once every Mac joined the store's chain again, each one opens every checkpoint, and every machine goes on and moves,
// unless the object it lost is one it is lost with (ADR-0260 points 7 and 15, and Consequences).
//
// A seed replays its run: it makes every ID, device key and choice. Only what CryptoKit draws differs, the machine keys,
// the nonces and the signatures, and with them the names that hash one: manifests, files and chunks.
@Suite(.timeLimit(.minutes(1))) struct RoamingModelTests {
    // Each catches a rule undone: the mark of a machine that runs (86), of a received checkpoint's disks (102) and the
    // disks' sync (all); a move that stopped leaves old disks (86), also after a backup (89), and goes on over a pointer
    // put back (138); an enable that a move here ended is over (86, 138, 394), also once a status read it (394); the
    // local maximum (64), the floor (138), a planted key protector (86, 102, 394) or archived object (89), a removal
    // this Mac made meanwhile (417), the sequence of a forced move over a pointer that doesn't verify (671) and a write
    // the engine's marks missed, which the next comparison finds (24). `make test-roaming-model` runs a range of its
    // own.
    static let seeds = sweep.map { range($0) ?? [] } ?? [24, 64, 86, 89, 102, 138, 394, 417, 671]

    static let sweep = ProcessInfo.processInfo.environment["OSMATES_ROAMING_SEEDS"]

    // A first and a last seed such as 1-200, or one seed to replay.
    static func range(_ text: String) -> [UInt64]? {
        let ends = text.split(separator: "-", omittingEmptySubsequences: false).map { UInt64($0) }
        guard (1...2).contains(ends.count), let first = ends[0], let last = ends[ends.count - 1], first <= last else {
            return nil
        }
        return Array(first...last)
    }

    @Test func aSweepRunsTheSeedsItNames() {
        if let sweep = Self.sweep {
            #expect(Self.range(sweep) != nil, "OSMATES_ROAMING_SEEDS is \(sweep), which names no seeds")
        }
        #expect(Self.range("3-5") == [3, 4, 5] && Self.range("73") == [73])
        for text in ["200-1", "1-", "-5", "", "1-x", "1-2-3"] {
            #expect(Self.range(text) == nil, "\(text)")
        }
    }

    @Test(.serialized, arguments: seeds) func aRunKeepsEachCheckpointToItsRoster(seed: UInt64) async throws {
        let run = try await Run(seed: seed)
        for _ in 0..<Run.steps {
            await run.step()
            if let broken = run.check() {
                Issue.record("seed \(seed): \(broken)\n\(run.log.joined(separator: "\n"))")
                return
            }
        }
        await run.settle()
        if let broken = run.check() ?? (run.converged ? run.checkOpened() : nil) {
            Issue.record("seed \(seed): \(broken)\n\(run.log.joined(separator: "\n"))")
        }
    }

    // A checkpoint that read no disk, or only the chunks a run's marks name, is checked as any other, which needs runs
    // that take one.
    @Test(arguments: [false, true]) func someRunsTakeACheckpointThatReadsNotEveryChunk(marked: Bool) async throws {
        for seed in Self.seeds {
            let run = try await Run(seed: seed)
            for _ in 0..<Run.steps {
                await run.step()
            }
            if (marked ? run.narrowed : run.unread) > 0 { return }
        }
        let read = marked ? "only marked chunks" : "no disk"
        Issue.record("none of \(Self.seeds.count) runs took a checkpoint that read \(read)")
    }

    // A write the marks missed, which the next comparison finds and sends as read, is checked as any other.
    @Test func someRunsMissAChunkThatTheNextComparisonFinds() async throws {
        for seed in Self.seeds {
            let run = try await Run(seed: seed)
            for _ in 0..<Run.steps {
                await run.step()
            }
            if run.missed > 0 { return }
        }
        Issue.record("none of \(Self.seeds.count) runs found a chunk the marks missed")
    }

    @Test func aSeedReplaysItsRun() async throws {
        var traces: [[String]] = []
        for _ in 0..<2 {
            let run = try await Run(seed: 73)
            for _ in 0..<Run.steps {
                await run.step()
            }
            await run.settle()
            traces.append(run.log + run.trace)
        }
        #expect(traces[0].count > 100)
        let differs = zip(traces[0], traces[1]).enumerated().first { $0.element.0 != $0.element.1 }
        #expect(differs == nil, "\(String(describing: differs))")
        #expect(traces[0].count == traces[1].count)
    }
}

extension RoamingModelTests {
    // SplitMix64: the same steps for a seed on every run.
    struct SeededRandom: RandomNumberGenerator {
        var state: UInt64

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }

        mutating func bytes(_ count: Int) -> Data {
            Data((0..<count).map { _ in UInt8(truncatingIfNeeded: next()) })
        }

        mutating func deviceKeys() throws -> DeviceKeys {
            DeviceKeys(
                deviceID: bytes(DeviceKeys.deviceIDSize), kind: .software,
                agreementKey: try P256.KeyAgreement.PrivateKey(rawRepresentation: bytes(32)),
                signingKey: try P256.Signing.PrivateKey(rawRepresentation: bytes(32)))
        }

        mutating func machineID() throws -> VirtualMachineID {
            let bytes = bytes(16)
            return try #require(
                VirtualMachineID(bytes.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }.uuidString))
        }
    }

    // The store as a run's Macs reach it: what they put there, and whose request or answer goes next while operations
    // overlap. Each operation is a lane, which waits before each request and before its answer until every other one
    // waits too, or ended, and the seed picks one of them. So one lane runs at a time, and nothing depends on the
    // scheduler.
    final class Wire: Sendable {
        @TaskLocal static var lane: Int?

        struct Sent {
            let mac: Int
            let key: String
            let manifest: Data
            let taken: Taken
        }

        // What an operation's send took its epoch by: the rosters its Mac held as it chose, when the last answer about
        // the machine's key protectors or the rosters came, and each key protector as it last read or put it. A roster
        // that lands after that covers the next send.
        struct Taken {
            var rosters: [Data] = []
            var protectors: [String: Data] = [:]
            var isChosen = false
        }

        private struct Operation: Hashable {
            let mac: Int
            let lane: Int?
        }

        private struct State {
            var macs: [RoamingTests.Mac] = []
            var taken: [Operation: Taken] = [:]
            var protectors: [(key: String, data: Data)] = []
            var pointers: [String: [Data]] = [:]
            var sent: [Sent] = []
            // What stands where someone with the credential put or deleted an object, and what the Macs left there.
            var planted: [String: (now: Data?, before: Data?)] = [:]
            var tampered: Set<String> = []
            var cut: Int?
            var random = SeededRandom(state: 0)
            var running: Set<Int> = []
            var waiting: [Int: CheckedContinuation<Void, Never>] = [:]

            mutating func next() -> CheckedContinuation<Void, Never>? {
                guard running.isEmpty, !waiting.isEmpty else { return nil }
                let lanes = waiting.keys.sorted()
                let lane = lanes[Int(random.next() % UInt64(lanes.count))]
                running.insert(lane)
                return waiting.removeValue(forKey: lane)
            }
        }

        private let fake: FakeS3
        private let state = Mutex(State())

        init(_ fake: FakeS3) {
            self.fake = fake
        }

        func follow(_ macs: [RoamingTests.Mac]) {
            state.withLock { $0.macs = macs }
        }

        func stores(of mac: Int) -> S3RoamingStores {
            S3RoamingStores(backoff: .zero) { request, bounds in
                await self.turn()
                var answer = Result { try RoamingTests.answer(request, within: bounds) }
                self.note(request, of: mac, answer: try? answer.get())
                if self.cuts(request) { answer = .failure(URLError(.timedOut)) }
                await self.turn()
                self.noteAnswered(request, to: mac)
                return try answer.get()
            }
        }

        // The next pointer that lands loses its answer, or so many requests after it do.
        func cutAtPointer(after requests: Int?) {
            state.withLock { $0.cut = requests }
        }

        private func cuts(_ request: URLRequest) -> Bool {
            let key = request.url.map { $0.path.split(separator: "/").dropFirst().joined(separator: "/") } ?? ""
            guard request.httpMethod == "PUT", key.hasSuffix("/pointer.json"), fake.object(at: key) == request.httpBody,
                let left = state.withLock({ $0.cut.take() })
            else { return false }
            fake.stop(after: max(left - 1, 0), committing: false)
            return left == 0
        }

        // MARK: - Turns

        // Runs each operation in a lane of its own, and gives their outcomes in order.
        func run(_ operations: [@Sendable () async -> String], random: SeededRandom) async -> [String] {
            state.withLock { state in
                state.random = random
                state.taken = [:]
                state.running = Set(operations.indices)
            }
            return await withTaskGroup(of: (Int, String).self) { group in
                for (lane, operation) in operations.enumerated() {
                    group.addTask {
                        await Self.$lane.withValue(lane) {
                            await self.turn()
                            let outcome = await operation()
                            self.state.withLock { state in
                                state.running.remove(lane)
                                return state.next()
                            }?.resume()
                            return (lane, outcome)
                        }
                    }
                }
                return await group.reduce(into: []) { $0.append($1) }.sorted { $0.0 < $1.0 }.map(\.1)
            }
        }

        func turn() async {
            guard let lane = Self.lane else { return }
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    state.withLock { state -> CheckedContinuation<Void, Never>? in
                        guard !Task.isCancelled else { return continuation }
                        state.running.remove(lane)
                        state.waiting[lane] = continuation
                        return state.next()
                    }?.resume()
                }
            } onCancel: {
                state.withLock { $0.waiting.removeValue(forKey: lane) }?.resume()
            }
        }

        // MARK: - What the Macs put

        private func note(_ request: URLRequest, of mac: Int, answer: (body: Data, response: HTTPURLResponse)?) {
            guard let url = request.url else { return }
            let operation = Operation(mac: mac, lane: Self.lane)
            let key = url.path.split(separator: "/").dropFirst().joined(separator: "/")
            let isProtector = key.contains("/keys/")
            let isPointer = key.hasSuffix("/pointer.json")
            guard isProtector || isPointer || key.contains("/manifests/") else { return }
            // A disable that stopped leaves its epochs' numbers to the next Mac that enables it.
            if request.httpMethod == "DELETE", isProtector { noteTampered(key) }
            // One whose answer was lost landed too.
            if request.httpMethod == "PUT", let body = request.httpBody, fake.object(at: key) == body {
                state.withLock { state in
                    if isPointer {
                        state.pointers[key, default: []].append(body)
                    } else if isProtector {
                        state.protectors.append((key, body))
                        state.taken[operation, default: Taken()].protectors[key] = body
                    } else {
                        state.sent.append(
                            Sent(mac: mac, key: key, manifest: body, taken: state.taken[operation] ?? Taken()))
                    }
                }
            } else if request.httpMethod == "GET", isProtector, let answer, answer.response.statusCode == 200 {
                state.withLock { $0.taken[operation, default: Taken()].protectors[key] = answer.body }
            }
        }

        private func noteAnswered(_ request: URLRequest, to mac: Int) {
            let query = request.url?.query(percentEncoded: false) ?? ""
            let asked = (request.url?.path ?? "") + query
            state.withLock { state in
                var taken = state.taken[Operation(mac: mac, lane: Self.lane)] ?? Taken()
                if query.contains("/keys/") {
                    taken.isChosen = false
                } else if !asked.contains("/keys/"), !asked.contains("/rosters/") {
                    taken.isChosen = true
                }
                if !taken.isChosen {
                    taken.rosters = state.macs[mac].rosters
                }
                state.taken[Operation(mac: mac, lane: Self.lane)] = taken
            }
        }

        // MARK: - What someone with the credential puts

        func plant(at key: String, _ change: (FakeS3) -> Void) {
            let before = object(at: key)
            change(fake)
            state.withLock { $0.planted[key] = (fake.object(at: key), before) }
            noteTampered(key)
        }

        // Someone with the credential ever put an object at `key` or deleted one, or a disable did.
        func noteTampered(_ key: String) {
            _ = state.withLock { $0.tampered.insert(key) }
        }

        func isTampered(_ key: String) -> Bool {
            state.withLock { $0.tampered.contains(key) }
        }

        func isPlanted(_ key: String) -> Bool {
            state.withLock { $0.planted[key].map { $0.now == fake.object(at: key) } ?? false }
        }

        // What the Macs left at `key`, whatever stands there since.
        func object(at key: String) -> Data? {
            isPlanted(key) ? state.withLock { $0.planted[key]?.before } : fake.object(at: key)
        }

        // Every key protector that landed, oldest first.
        var protectors: [(key: String, data: Data)] {
            state.withLock { $0.protectors }
        }

        // Every pointer that landed at `key`, oldest first.
        func pointers(at key: String) -> [Data] {
            state.withLock { $0.pointers[key] ?? [] }
        }

        // Someone put a pointer there that a Mac wrote before the last one.
        func isPutBack(at key: String) -> Bool {
            let landed = pointers(at: key)
            return fake.object(at: key).map { $0 != landed.last && landed.contains($0) } ?? false
        }

        func takeSent() -> [Sent] {
            state.withLock { state in
                defer { state.sent = [] }
                return state.sent
            }
        }
    }

    // What a step does: whose osmatesd serves it, as a change of the store or a machine's request, which wait for the
    // ones of their own kind.
    struct Action: Sendable {
        var stores: Set<Int> = []
        var machines: Set<Int> = []
        let title: String
        // The Macs the person lets in, by which Mac, whose chains held these rosters before.
        var letsIn: (macs: [Int], by: Int, before: Set<RosterName>)?
        var joinsWithTheRecoveryKey: Int?
        var moves: (mac: Int, machine: Int, roamingID: String)?
        // Before its request, the guest wrote to the machine's disks there.
        var works: (mac: Int, machine: Int)?
        // The machine runs there meanwhile, writes to its disks after, and is turned off by force.
        var runs: (mac: Int, machine: Int)?
        var forces: Int?
        var enables: (mac: Int, machine: Int)?
        var disables: (mac: Int, machine: Int, here: Bool)?
        var removesTheStoreOf: Int?
        // A backup puts a bundle back there.
        var restores: (mac: Int, machine: Int)?
        var putsBack: (machine: Int, roamingID: String)?
        // Someone with the credential does it, who is no Mac's osmatesd.
        var attacks: Bool { stores.isEmpty && machines.isEmpty }
        let run: @Sendable () async -> String

        func overlaps(_ other: Action) -> Bool {
            stores.isDisjoint(with: other.stores) && machines.isDisjoint(with: other.machines)
        }
    }

    // A roster as a key protector names it: two that forked with the same number and Macs are one to it.
    struct RosterName: Hashable {
        let number: UInt64
        let recipients: Set<String>

        init(_ roster: Roster) {
            number = roster.number
            recipients = roster.recipients
        }

        init(_ protector: RoamingKeyProtector) {
            number = protector.roster
            recipients = Set(protector.recipients)
        }
    }

    final class Run {
        typealias Mac = RoamingTests.Mac

        static let steps = 24
        static let comparesMarksEvery = 2

        var random: SeededRandom
        // Unclean stops and missed writes draw from their own stream, so a seed's other choices stay as they were.
        var faults: SeededRandom
        let fake = FakeS3()
        let wire: Wire
        let macs: [Mac]
        let devices: [DeviceKeys]
        let ids: [String]
        let secret: Data
        let names = ["box", "dev"]
        var machines: [VirtualMachineID] = []
        private(set) var log: [String] = []

        // Each key a Mac, by device ID, could ever open: from a key protector put in the store, or its own.
        var obtained: [String: Set<Data>] = [:]
        // Each checkpoint's key with the roster it went out under, those of the chains a join brought it into, and the
        // Macs outside it, until the person lets one in again to a chain with one of those rosters.
        var watches: [(what: String, key: Data, rosters: Set<RosterName>, outsiders: Set<String>)] = []
        var protectorsRead = 0
        var chainsRead: [[Data]: RosterChain] = [:]
        var local: [String: [UInt64: Data]] = [:]
        var problems: [String] = []
        // The Macs whose last join with the recovery key didn't end, which the person tries again.
        var unfinished: Set<Int> = []
        // The machines an enable gave a pointer in place of one that was gone or didn't verify, one above the highest
        // sequence its Mac kept. One that missed a forced move starts below what another Mac saw, which takes it for a
        // rollback until its checkpoints pass that (ADR-0260 point 6).
        var restarted: Set<Int> = []
        // The disks' contents by the byte their first chunk holds, each with the one it was written over and the second
        // chunk it left, changed or zeroed.
        var versions: UInt8 = 0
        var parents: [UInt8: UInt8] = [:]
        var seconds: [UInt8: UInt8] = [:]
        // The content each manifest carries, by its digest, and by roamingID the machine's newest disks with the newest
        // checkpoint a pointer named and the Mac it named.
        var contents: [String: UInt8] = [:]
        var newest: [String: Newest] = [:]
        // The roamingIDs whose pointer someone ever put back.
        var putBack: Set<String> = []
        // Each bundle of a machine as it was once, oldest first, by place.
        var backups: [String: [FakeRoamingBundles.Machine]] = [:]
        // The machines a forced move took, and the roamingIDs an enable made a lost pointer of or whose pointer someone
        // put back, since the store last showed a newer one that verifies.
        var forced: Set<Int> = []
        var lost: Set<String> = []
        // The rosters a Mac held as the person removed the store from it.
        var forgotten: Set<RosterName> = []
        // Every Mac on the store's chain after `settle()`.
        private(set) var converged = false
        // The checkpoints that took their index's chunks and read no disk.
        var unread: Int { macs.reduce(0) { $0 + $1.library.unreadCheckpoints } }
        // Those that read only the chunks a run's marks name.
        var narrowed: Int { macs.reduce(0) { $0 + $1.library.narrowedCheckpoints } }
        // The comparisons that found a chunk the marks missed.
        var missed: Int {
            macs.reduce(0) { sum, mac in
                sum + mac.audit.notes.count { if case .roamingMarksMissed = $0 { true } else { false } }
            }
        }

        init(seed: UInt64) async throws {
            var random = SeededRandom(state: seed)
            let wire = Wire(fake)
            devices = try (0..<3).map { _ in try random.deviceKeys() }
            macs = zip(["Studio", "Air", "Mini"], devices).enumerated().map { index, mac in
                let roamingIDs = IDs(SeededRandom(state: random.next()))
                return Mac(
                    mac.0, comparesMarksEvery: Self.comparesMarksEvery, keys: FakeDeviceKeyStore(mac.1),
                    stores: wire.stores(of: index),
                    makeRoamingID: { roamingIDs.next() })
            }
            wire.follow(macs)
            self.wire = wire
            ids = devices.map(\.deviceID.hexText)
            secret = random.bytes(32)
            self.random = random
            faults = SeededRandom(state: seed ^ 0xFA17_5EED_FA17_5EED)
            try await RoamingTests.made(fake, by: macs[0], secret: secret)
            try await RoamingTests.joined(macs[1], fake, approvedBy: macs[0])
            try await RoamingTests.joined(macs[2], fake, approvedBy: macs[0])
            for (index, name) in names.enumerated() {
                let id = try self.random.machineID()
                versions += 1
                seconds[versions] = 0
                machines.append(RoamingMachineTests.linux(name, on: macs[index], chunks: [versions, 0], id: id))
                // Half the time its first enable lost the pointer's answer.
                let isCut = pick(2) == 0
                wire.cutAtPointer(after: isCut ? 0 : nil)
                let enabled = await outcome { try await self.macs[index].enable(name) }
                fake.resume()
                try #require(isCut != (enabled == "ok"))
                if isCut { try await followEnable(index, by: macs[(index + 1) % 3]) }
            }
            observe()
            machines.indices.forEach(followDisks)
            backUp()
        }

        // What came of an enable that lost its answer: nothing yet, a move here that ended it, or another Mac that took the
        // machine and worked on it, and a move back that lost its answer too.
        private func followEnable(_ machine: Int, by other: Mac) async throws {
            let (mac, name) = (macs[machine], names[machine])
            switch pick(4) {
            case 0, 1: return
            case 2: _ = try await mac.moveHere(name)
            default:
                let roamingID = try #require(roamingID(machine))
                try await ticking {
                    _ = try await other.moveHere(roamingID, force: force(roamingID, to: machine))
                    let taker = (machine + 1) % 3
                    await start(machine, on: taker)
                    guestWrites(machine, on: taker)
                    ends(machine, on: taker)
                    _ = try await other.park(name)
                    await other.roaming.historiesEnded()
                }
                wire.cutAtPointer(after: 0)
                try #require(await outcome { try await mac.moveHere(roamingID) } != "ok")
                fake.resume()
            }
        }

        // Each request as the store took it, without what follows the folders whose names are drawn.
        var trace: [String] {
            fake.requests.map { request in
                let path = request.path.split(separator: "/")
                let drawn = path.firstIndex { ["chunks", "files", "manifests", "probe"].contains($0) }
                return "\(request.method) \(path[...(drawn ?? path.count - 1)].joined(separator: "/")) \(request.query)"
            }
        }

        // MARK: - Steps

        func step() async {
            // The person's next action comes after any forced move's two minutes.
            for mac in macs {
                mac.clock.advance(by: .seconds(121))
            }
            var actions: [Action] = []
            repeat {
                guard let next = action(beside: actions) else { break }
                actions.append(next)
            } while actions.count < 3 && pick(3) == 0
            let stop = pick(4) == 0 ? (after: pick(40), committing: pick(2) == 0) : nil
            if let stop {
                fake.stop(after: stop.after, committing: stop.committing)
            }
            let moves = actions.contains { $0.moves != nil }
            let cut = stop == nil && pick(moves ? 2 : 4) == 0 ? pick(6) : nil
            wire.cutAtPointer(after: cut)
            let standing = machines.indices.filter { roamingID($0).flatMap(pointer) != nil }
            for (mac, machine) in actions.compactMap(\.works) {
                await start(machine, on: mac)
                guestWrites(machine, on: mac)
                ends(machine, on: mac)
            }
            for (mac, machine) in actions.compactMap(\.runs) {
                await start(machine, on: mac)
            }
            let before = machines.indices.map { machine in macs.indices.map { copy(on: $0, machine) } }
            for (machine, roamingID) in actions.compactMap(\.putsBack) {
                putBack.insert(roamingID)
                // Another Mac that has it as its own answers, or goes on from its own pointer.
                if macs.indices.contains(where: {
                    isMachinesMac($0, roamingID) && ids[$0] != newest[roamingID]?.mac
                }) {
                    restarted.insert(machine)
                }
            }
            let reverted = actions.compactMap(\.restores).filter { hasTheMachine($0.mac, $0.machine) }
            // One that another Mac took, and that doesn't know it yet, goes on from the backup once that pointer goes.
            for (mac, machine) in actions.compactMap(\.restores) {
                if let roamingID = roamingID(machine), isMachinesMac(mac, roamingID),
                    newest[roamingID].map({ $0.mac != ids[mac] }) == true
                {
                    restarted.insert(machine)
                }
            }
            forced.formUnion(actions.compactMap(\.forces))
            lost.formUnion(lostPointers(to: actions))
            let wired = SeededRandom(state: random.next())
            var outcomes = await ticking { await wire.run(actions.map(\.run), random: wired) }
            wire.cutAtPointer(after: nil)
            fake.resume()
            // The probe of a store added again sends its requests side by side, which no lane does.
            for (index, action) in actions.enumerated() where outcomes[index] == "ok" {
                guard let mac = action.removesTheStoreOf else { continue }
                let joined = await Self.ended { try await self.macs[mac].join(self.fake, recoveryKey: self.secret) }
                outcomes[index] = "removed, \(joined)"
            }
            let lines = zip(actions, outcomes).map { "\($0.title): \($1)" }.joined(separator: " | at once: ")
            let stopped =
                stop.map { " (stops after \($0.after)\($0.committing ? ", applied" : ""))" }
                ?? cut.map { " (stops at \($0) of a pointer)" } ?? ""
            log.append("\(log.count + 1). \(lines)\(stopped)")
            for move in actions.compactMap(\.moves) {
                dropKeys(move.mac, move.machine, move.roamingID)
            }
            for (mac, machine) in actions.compactMap(\.restores) {
                local[place(mac, machine)] = macs[mac].library.machine(machines[machine])?.keys?.epochs
            }
            for (mac, machine) in reverted {
                revertNewest(machine, on: mac)
            }
            observe()
            for (mac, machine) in actions.compactMap(\.runs) {
                guestWrites(machine, on: mac)
                ends(machine, on: mac)
            }
            checkSeeds()
            for machine in machines.indices {
                for mac in macs.indices {
                    checkDisabled(machine, on: mac, before[machine][mac], after: actions)
                }
                followDisks(of: machine)
            }
            backUp()
            for (action, outcome) in zip(actions, outcomes) {
                if let move = action.moves, outcome == "ok" {
                    checkMoved(move.machine, to: move.mac, before[move.machine][move.mac])
                }
                if let letsIn = action.letsIn {
                    letIn(letsIn.macs, by: letsIn.by, whoseChainsWere: letsIn.before)
                }
                if let mac = action.joinsWithTheRecoveryKey {
                    if outcome == "ok" { unfinished.remove(mac) } else { unfinished.insert(mac) }
                }
                if let (_, machine) = action.enables, outcome == "ok",
                    actions.count > 1 || !standing.contains(machine)
                {
                    restarted.insert(machine)
                }
                if let mac = action.removesTheStoreOf, outcome.hasPrefix("removed") {
                    forgotten.formUnion(action.letsIn?.before ?? [])
                    if outcome == "removed, ok" { unfinished.remove(mac) } else { unfinished.insert(mac) }
                    for machine in machines.indices where holders(machine).contains(mac) {
                        guard let roamingID = copy(on: mac, machine)?.roaming?.roamingID,
                            pointer(roamingID)?.mac == ids[mac], !isPutBack(roamingID)
                        else { continue }
                        problems.append("\(name(mac)) removed the store of \(names[machine]), which is there")
                    }
                }
            }
        }

        // MARK: - The guest

        // A start notes its run only where the machine roams, and the run marks what it changes.
        private func start(_ machine: Int, on mac: Int) async {
            let library = macs[mac].library
            if copy(on: mac, machine)?.roaming != nil {
                _ = try? await library.noteRun(machines[machine], marking: RoamingMachineTests.chunk)
            }
            library.change(machines[machine]) { $0.isRunning = true }
        }

        // A third of the writes the run's marks miss where the next checkpoint they narrow compares, which must find
        // them; a miss before a checkpoint that keeps them would leave a wrong one in the store, which N bounds.
        private func guestWrites(_ machine: Int, on mac: Int) {
            guard let was = version(on: mac, machine) else { return }
            versions += 1
            parents[versions] = was
            seconds[versions] = [seconds[was] ?? 0, seconds[was] ?? 0, 0, versions][pick(4)]
            let disk = disk(versions)
            let library = macs[mac].library
            let bundle = library.machine(machines[machine])
            if bundle?.marks != nil, bundle?.index?.sinceFullRead == Self.comparesMarksEvery - 1, fault(3) {
                library.changeUnmarked(machines[machine]) { $0.disks["disk.img"] = disk }
            } else {
                library.change(machines[machine]) { $0.disks["disk.img"] = disk }
            }
        }

        // A quarter of the runs are turned off by force, which leaves no marks.
        private func ends(_ machine: Int, on mac: Int) {
            macs[mac].library.stop(machines[machine], cleanly: !fault(4))
        }

        private func fault(_ oneIn: Int) -> Bool {
            faults.next() % UInt64(oneIn) == 0
        }

        private func disk(_ version: UInt8) -> FakeRoamingBundles.Disk {
            RoamingMachineTests.disk([version, seconds[version] ?? 0])
        }

        private func chunks(of disk: FakeRoamingBundles.Disk, by key: MachineKey, size: Int) -> [ChunkID] {
            stride(from: 0, to: disk.bytes.count, by: size).map { offset in
                disk.holes.contains(UInt64(offset))
                    ? .zero : key.chunkID(of: disk.bytes[offset..<min(offset + size, disk.bytes.count)])
            }
        }

        // Every disk is whole, whichever moves wrote it, and an index without the mark has its checkpoint's disks,
        // synced (ADR-0260 point 18).
        private func checkSeeds() {
            for machine in machines.indices {
                for mac in macs.indices {
                    guard let bundle = macs[mac].library.machine(machines[machine]),
                        let version = version(on: mac, machine)
                    else { continue }
                    if bundle.disks["disk.img"]?.bytes != disk(version).bytes {
                        problems.append("\(place(mac, machine)) has disks \(version) with another's second chunk")
                    }
                    guard !bundle.ranSinceIndex, let index = bundle.index, let checkpoint = contents[index.manifest]
                    else { continue }
                    if version != checkpoint {
                        problems.append("\(place(mac, machine)) has disks \(version) for the index of \(checkpoint)")
                    } else if bundle.synced != bundle.disks {
                        problems.append("\(place(mac, machine)) has an index of disks \(version), which no sync wrote")
                    }
                }
            }
        }

        // MARK: - Whose disks are the machine's

        struct Newest {
            var disks: UInt8
            var checkpoint: UInt8
            var manifest: String
            var mac: String?
        }

        private struct Copy {
            let roaming: MachineRoaming?
            let standing: RoamingStanding?
            let hasPointer: Bool
        }

        private func copy(on mac: Int, _ machine: Int) -> Copy? {
            guard let bundle = macs[mac].library.machine(machines[machine]) else { return nil }
            let roaming = bundle.configuration.roaming
            let record = roaming.flatMap { record(mac, $0.roamingID) }
            let pointer = roaming.flatMap { fake.object(at: RoamingMachineTests.pointerKey($0.roamingID)) }
            return Copy(
                roaming: roaming, standing: roaming.map { RoamingStanding($0, record: record, me: ids[mac]) },
                hasPointer: pointer != nil)
        }

        private func standing(_ mac: Int, _ machine: Int) -> RoamingStanding? {
            copy(on: mac, machine)?.standing
        }

        // The machine's disks are in its bundle there: no other Mac took it.
        private func hasTheMachine(_ mac: Int, _ machine: Int) -> Bool {
            guard let roamingID = copy(on: mac, machine)?.roaming?.roamingID else { return false }
            switch standing(mac, machine) {
            case .here, .enabling: return newest[roamingID].map { $0.mac == ids[mac] } ?? true
            // A backup from before its move put back an older bundle.
            case .arriving:
                return record(mac, roamingID)?.pointer?.arriving == false && newest[roamingID]?.mac == ids[mac]
            case .parking, .parked, .fork, nil: return false
            }
        }

        // To the machine a backup's bundle is a revert on its Mac: to the disks it brings, or to the checkpoint when it
        // is one from before this Mac had the machine (ADR-0260 point 12).
        private func revertNewest(_ machine: Int, on mac: Int) {
            guard let roamingID = copy(on: mac, machine)?.roaming?.roamingID, var now = newest[roamingID] else {
                return
            }
            if standing(mac, machine) != .arriving, let disks = version(on: mac, machine) {
                now.checkpoint = disks
            }
            now.disks = now.checkpoint
            newest[roamingID] = now
        }

        private func backUp() {
            for machine in machines.indices {
                for mac in macs.indices {
                    guard let bundle = macs[mac].library.machine(machines[machine]), bundle.configuration.roaming != nil
                    else { continue }
                    let last = backups[place(mac, machine)]?.last
                    guard last?.configuration.roaming != bundle.configuration.roaming || last?.disks != bundle.disks
                    else { continue }
                    backups[place(mac, machine), default: []].append(bundle)
                }
            }
        }

        private func isPutBack(_ roamingID: String) -> Bool {
            wire.isPutBack(at: RoamingMachineTests.pointerKey(roamingID))
        }

        // No Mac takes it any more: it is gone, or a Mac signed it that a removal took out of the store unrecorded, as
        // one whose pointer someone put back.
        private func isLost(checkpoint digest: String, of roamingID: String) -> Bool {
            guard let chain = storeChain(),
                let data = fake.object(at: RoamingTests.key(RoamingObjectKey.manifest(roamingID, digest))),
                let signer = try? SealedManifest(data, digest: digest).signer
            else { return true }
            return chain.newest.mac(signer) == nil
                && !chain.removed.contains { removed in
                    removed.mac.device == signer && removed.machines.contains { $0.manifest == digest }
                }
        }

        private func version(on mac: Int, _ machine: Int) -> UInt8? {
            macs[mac].library.machine(machines[machine])?.disks["disk.img"]?.bytes.first
        }

        // Whether `version` is `other`, or was written over it.
        private func holds(_ version: UInt8, _ other: UInt8) -> Bool {
            var next: UInt8? = version
            while let one = next {
                if one == other { return true }
                next = parents[one]
            }
            return false
        }

        // The roamingIDs whose pointer is gone or doesn't verify for a Mac that enables it, before or during the step.
        private func lostPointers(to actions: [Action]) -> Set<String> {
            var lost = Set<String>()
            for (mac, machine) in actions.compactMap(\.enables) {
                guard let roamingID = copy(on: mac, machine)?.roaming?.roamingID else { continue }
                let seen = pointer(roamingID) != nil && pointer(roamingID, in: chain(held(mac))) != nil
                if !seen || actions.count > 1 { lost.insert(roamingID) }
            }
            return lost
        }

        // The machine's disks are those of the Mac its pointer names once its bundle does too, and its checkpoint's
        // until then. They only go forward, but for a forced move, an enable that made a lost pointer again or a move
        // over one put back, both over work no checkpoint carried, and what a Mac that missed it answers (ADR-0260
        // point 6).
        private func followDisks(of machine: Int) {
            for roamingID in roamingIDs(machine) {
                guard !isPutBack(roamingID) else {
                    lost.insert(roamingID)
                    continue
                }
                guard let pointer = pointer(roamingID), let checkpoint = contents[pointer.manifest] else { continue }
                var disks = checkpoint
                if let mac = ids.firstIndex(where: { $0 == pointer.mac }),
                    copy(on: mac, machine)?.roaming?.roamingID == roamingID, standing(mac, machine) == .here
                {
                    disks = version(on: mac, machine) ?? checkpoint
                }
                if let was = newest[roamingID], !forced.contains(machine), !restarted.contains(machine),
                    !holds(disks, was.disks),
                    !lost.contains(roamingID)
                        || !holds(disks, was.checkpoint) && !keysAreLost(roamingID)
                            && !isLost(checkpoint: was.manifest, of: roamingID)
                {
                    problems.append("\(names[machine]) went from disks \(was.disks) to \(disks) with no forced move")
                }
                // Another Mac that had it when someone put a pointer back still does, and takes it back or loses it.
                if lost.contains(roamingID),
                    macs.indices.contains(where: { ids[$0] != pointer.mac && isMachinesMac($0, roamingID) })
                {
                    restarted.insert(machine)
                }
                newest[roamingID] = Newest(
                    disks: disks, checkpoint: checkpoint, manifest: pointer.manifest, mac: pointer.mac)
                // One with no answer is sent again by its Mac's next request (ADR-0260 point 6).
                if !macs.indices.contains(where: {
                    record($0, roamingID)?.unresolved.contains { $0.kind == .forcedMove } == true
                }) {
                    forced.remove(machine)
                }
                lost.remove(roamingID)
            }
        }

        // A move here that ended has the disks of the checkpoint it took, whatever the Mac's copy had.
        private func checkMoved(_ machine: Int, to mac: Int, _ before: Copy?) {
            guard before?.standing != .here, before?.standing != .enabling,
                let roamingID = copy(on: mac, machine)?.roaming?.roamingID, let pointer = pointer(roamingID),
                pointer.mac == ids[mac], let checkpoint = contents[pointer.manifest],
                let disks = version(on: mac, machine), disks != checkpoint
            else { return }
            problems.append("\(name(mac)) moved \(names[machine]) with disks \(checkpoint) and has \(disks)")
        }

        // A machine that a Mac disabled starts there with its newest disks, and so does one whose pointer a disable that
        // stopped deleted. What the store keeps after `--local` goes on from its checkpoint.
        private func checkDisabled(_ machine: Int, on mac: Int, _ before: Copy?, after actions: [Action]) {
            let disables = actions.compactMap(\.disables).filter { $0.machine == machine }
            guard let roaming = before?.roaming, let disable = disables.first(where: { $0.mac == mac }) else { return }
            let deletes =
                !disable.here && before?.hasPointer == true && disables.count == 1
                && !actions.contains(where: \.attacks)
            let isGone = deletes && fake.object(at: RoamingMachineTests.pointerKey(roaming.roamingID)) == nil
            guard copy(on: mac, machine)?.roaming == nil || isGone,
                let was = newest.removeValue(forKey: roaming.roamingID), let disks = version(on: mac, machine),
                !holds(disks, was.disks), !forced.contains(machine), !restarted.contains(machine)
            else { return }
            // One that missed a forced move can't know without its store (ADR-0260 point 22).
            if disable.here, was.mac != ids[mac], before?.standing == .here || before?.standing == .enabling { return }
            problems.append("\(name(mac)) kept disks \(disks) of \(names[machine]), whose newest are \(was.disks)")
        }

        // The two minutes after a forced move pass once its Mac waits for them, and no DELETE's deadline does.
        private func ticking<T>(_ body: () async throws -> T) async rethrows -> T {
            let tickers = macs.map { mac in
                Task {
                    while await mac.clock.untilSleeper(dueAt: mac.clock.now.advanced(by: .seconds(120))) {
                        mac.clock.advance(by: .seconds(121))
                    }
                }
            }
            defer {
                for ticker in tickers {
                    ticker.cancel()
                }
            }
            return try await body()
        }

        // One the store as it is has a use for, beside the `others` it runs at once with.
        private func action(beside others: [Action]) -> Action? {
            for _ in 0..<20 {
                if pick(2) == 0, let action = goOn(), others.allSatisfy(action.overlaps) { return action }
                let kind = pick(156)
                let action =
                    switch kind {
                    case 0..<27: checkpoint()
                    case 27..<36: park()
                    case 36..<50: move(forced: false)
                    case 50..<72: move(forced: true)
                    case 72..<80: enable()
                    case 80..<86: disable()
                    case 86..<94: approve()
                    case 94..<102: remove()
                    case 102..<114: attack()
                    case 114..<125: joinWithTheRecoveryKey()
                    case 125..<137: plant()
                    case 137..<140: removeStore(from: pick(3))
                    case 140..<147: putPointerBack()
                    case 147..<151: showStatus()
                    default: putBundleBack()
                    }
                if let action, others.allSatisfy(action.overlaps) { return action }
            }
            return nil
        }

        private func pick(_ count: Int) -> Int {
            Int(random.next() % UInt64(max(count, 1)))
        }

        private func pick<T>(_ items: [T]) -> T? {
            items.isEmpty ? nil : items[pick(items.count)]
        }

        private func quiet() async {
            for mac in macs {
                await mac.roaming.historiesEnded()
            }
        }

        // A machine's request and the history job it starts, which ends in its lane.
        private static func machine<T>(_ mac: Mac, _ body: () async throws -> T) async -> String {
            let outcome = await ended(body)
            await mac.roaming.historiesEnded()
            return outcome
        }

        private func name(_ mac: Int) -> String {
            ["Studio", "Air", "Mini"][mac]
        }

        // Its history job ends before the next operation, whose requests would otherwise race the job's.
        private func outcome<T>(_ body: () async throws -> T) async -> String {
            let outcome = await Self.ended(body)
            await quiet()
            return outcome
        }

        private static func ended<T>(_ body: () async throws -> T) async -> String {
            do {
                _ = try await body()
                return "ok"
            } catch ServiceError.roaming(let problem) {
                return "\(problem)".prefix(90).description
            } catch {
                return "\(error)".prefix(90).description
            }
        }

        // The Macs whose bundle of a machine names them.
        private func holders(_ machine: Int) -> [Int] {
            macs.indices.filter { macs[$0].library.machine(machines[machine])?.configuration.roaming?.mac == ids[$0] }
        }

        // The machine's roamingID that has a pointer in the store, or any a bundle names.
        private func roamingID(_ machine: Int) -> String? {
            let sorted = roamingIDs(machine)
            return sorted.first { wire.object(at: RoamingMachineTests.pointerKey($0)) != nil } ?? sorted.first
        }

        private func roamingIDs(_ machine: Int) -> [String] {
            Set(macs.compactMap { $0.library.machine(machines[machine])?.configuration.roaming?.roamingID }).sorted()
        }

        private func storeChain() -> RosterChain? {
            chain(storedRosters())
        }

        private func chain(_ rosters: [Data]) -> RosterChain? {
            if let chain = chainsRead[rosters] { return chain }
            chainsRead[rosters] = try? RosterChain(bytes: rosters)
            return chainsRead[rosters]
        }

        private func members() -> [Int] {
            guard let newest = storeChain()?.newest else { return [] }
            return macs.indices.filter { newest.mac(ids[$0]) != nil }
        }

        private func checkpoint() -> Action? {
            let machine = pick(2)
            guard let mac = pick(holders(machine)) else { return nil }
            let (sender, name) = (macs[mac], names[machine])
            let (works, runs) = (canRun(machine, on: mac), pick(4) == 0)
            return Action(
                machines: [mac], title: "\(self.name(mac)) checkpoints \(name)\(works && runs ? " as it runs" : "")",
                works: works ? (mac, machine) : nil, runs: works && runs ? (mac, machine) : nil
            ) {
                await Self.machine(sender) { try await sender.checkpoint(name) }
            }
        }

        // As `Roaming.allowStart` has it.
        private func canRun(_ machine: Int, on mac: Int) -> Bool {
            guard standing(mac, machine) == .here, let roamingID = copy(on: mac, machine)?.roaming?.roamingID else {
                return false
            }
            return record(mac, roamingID)?.unresolved.contains { $0.kind == .park } != true
        }

        private func park() -> Action? {
            let machine = pick(2)
            guard let mac = pick(holders(machine)) else { return nil }
            let (sender, name) = (macs[mac], names[machine])
            return Action(machines: [mac], title: "\(self.name(mac)) parks \(name)") {
                await Self.machine(sender) { try await sender.park(name) }
            }
        }

        private func move(forced: Bool) -> Action? {
            let machine = pick(2)
            return move(machine, to: pick(3), forced: forced)
        }

        private func move(_ machine: Int, to mac: Int, forced: Bool) -> Action? {
            guard let roamingID = roamingID(machine) else { return nil }
            let force = forced ? force(roamingID, to: mac) : nil
            let mover = macs[mac]
            return Action(
                machines: [mac], title: "\(name(mac)) \(forced ? "forces" : "moves") \(names[machine]) here",
                moves: (mac, machine, roamingID), forces: forced ? machine : nil
            ) { [force] in
                await Self.machine(mover) { try await mover.moveHere(roamingID, force: force) }
            }
        }

        // A move here gives the copy it finds the store's keys, which are its own but for an epoch whose key protector
        // someone put or deleted.
        private func dropKeys(_ mac: Int, _ machine: Int, _ roamingID: String) {
            let place = place(mac, machine)
            local[place] = local[place]?.filter { epoch, _ in
                !wire.isTampered(RoamingTests.key(RoamingObjectKey.keyProtector(roamingID, epoch: epoch)))
            }
        }

        private func place(_ mac: Int, _ machine: Int) -> String {
            "\(name(mac))'s \(names[machine])"
        }

        private func force(_ roamingID: String, to mac: Int) -> RoamingPointer.Force {
            let pointer = pointer(roamingID)
            return RoamingPointer.Force(mac: pointer?.mac ?? ids[mac], sequence: pointer?.sequence ?? 0)
        }

        // The one in the store, when it verifies.
        private func pointer(_ roamingID: String) -> RoamingPointer? {
            pointer(roamingID, in: storeChain())
        }

        private func pointer(_ roamingID: String, in chain: RosterChain?) -> RoamingPointer? {
            guard let chain, let data = fake.object(at: RoamingMachineTests.pointerKey(roamingID)) else { return nil }
            return try? SignedRoamingPointer(json: data).accept(in: chain, roamingID: roamingID, last: .max)
        }

        // What the person may ask of a Mac whose move of a machine, or enable of one, stopped.
        private func goOn() -> Action? {
            let stopped = machines.indices.flatMap { machine in
                macs.indices.filter { [.arriving, .enabling].contains(standing($0, machine)) }.map { ($0, machine) }
            }
            guard let (mac, machine) = pick(stopped) else { return nil }
            return switch pick(11) {
            case 0: enable(machine, on: mac)
            case 1: disable(machine, on: mac, here: false)
            case 2: disable(machine, on: mac, here: true)
            case 3: removeStore(from: mac)
            case 4: putPointerBack(machine)
            case 5: putBundleBack(machine, on: mac)
            case 6: showStatus(on: mac)
            case 7: deletePointer(machine)
            default: move(machine, to: mac, forced: false)
            }
        }

        private func enable() -> Action? {
            let machine = pick(2)
            let holding = macs.indices.filter { macs[$0].library.machine(machines[machine]) != nil }
            return pick(holding).map { enable(machine, on: $0) }
        }

        private func enable(_ machine: Int, on mac: Int) -> Action {
            let (sender, name) = (macs[mac], names[machine])
            let runs = pick(3) == 0 && (copy(on: mac, machine)?.roaming == nil || canRun(machine, on: mac))
            return Action(
                machines: [mac], title: "\(self.name(mac)) enables \(name)\(runs ? " as it runs" : "")",
                runs: runs ? (mac, machine) : nil, enables: (mac, machine)
            ) {
                await Self.machine(sender) { try await sender.enable(name) }
            }
        }

        private func disable() -> Action? {
            let machine = pick(2)
            guard let mac = pick(macs.indices.filter { copy(on: $0, machine)?.roaming != nil }) else { return nil }
            return disable(machine, on: mac, here: pick(4) == 0)
        }

        private func disable(_ machine: Int, on mac: Int, here: Bool) -> Action {
            let (sender, name) = (macs[mac], names[machine])
            return Action(
                machines: [mac], title: "\(self.name(mac)) disables \(name)\(here ? " here" : "")",
                disables: (mac, machine, here)
            ) {
                await Self.machine(sender) { try await sender.machine(.disable(machine: name, local: here)) }
            }
        }

        // The person removes the store from a Mac, and adds it there again with the recovery key.
        private func removeStore(from mac: Int) -> Action {
            let leaving = macs[mac]
            return Action(
                stores: [mac], machines: [mac], title: "\(name(mac)) removes the store",
                letsIn: (Array(macs.indices), mac, chains(mac)), removesTheStoreOf: mac
            ) {
                await Self.ended { try await leaving.roaming.roaming(.removeStore("home")) }
            }
        }

        private func approve() -> Action? {
            let inside = members()
            guard let mac = pick(macs.indices.filter { !inside.contains($0) }), let by = pick(inside) else {
                return nil
            }
            let (joining, approving) = (macs[mac], macs[by])
            return Action(
                stores: [mac, by], title: "\(name(mac)) asks to join and \(name(by)) approves it",
                letsIn: ([mac], by, chains(by))
            ) {
                let asked = await Self.ended { try await joining.join() }
                return asked + ", " + (await Self.ended { try await approving.approve(joining) })
            }
        }

        private func remove() -> Action? {
            let inside = members()
            guard let mac = pick(inside), let by = pick(inside.filter { $0 != mac }) else { return nil }
            let (removed, removing) = (macs[mac], macs[by])
            return Action(stores: [by], title: "\(name(by)) removes \(name(mac))") {
                await Self.ended { try await removing.remove(removed) }
            }
        }

        // A Mac outside the roster still holds the store's credential: it deletes rosters from one on, a key protector or
        // a pointer, puts something at a key protector's place, or puts back one that was there.
        private func attack() -> Action? {
            let inside = members()
            guard let mac = pick(macs.indices.filter { !inside.contains($0) }) else { return nil }
            let root = RoamingTests.prefix + "/"
            let (fake, wire, who) = (fake, wire, name(mac))
            func deletes(_ keys: [String], _ what: String) -> Action {
                Action(title: "\(who) deletes \(what)") {
                    for key in keys {
                        await wire.turn()
                        wire.noteTampered(key)
                        fake.delete(at: key)
                    }
                    return "ok"
                }
            }
            func puts(_ data: Data, at key: String, _ what: String) -> Action {
                Action(title: "\(who) puts \(what) at \(key.dropFirst(root.count))") {
                    await wire.turn()
                    wire.noteTampered(key)
                    fake.put(data, at: key)
                    return "ok"
                }
            }
            switch pick(5) {
            case 0:
                let numbered = fake.keys.compactMap { key in
                    RoamingObjectKey.rosterNumber(String(key.dropFirst(root.count))).map { (key: key, number: $0) }
                }
                guard let top = numbered.map(\.number).max(), top > 1 else { return nil }
                let from = UInt64(pick(Int(top - 1))) + 2
                return deletes(numbered.filter { $0.number >= from }.map(\.key), "rosters \(from) to \(top)")
            case 1:
                guard let key = pick(fake.keys.filter { $0.contains("/keys/") }) else { return nil }
                return deletes([key], String(key.dropFirst(root.count)))
            case 2:
                guard let key = pick(fake.keys.filter { $0.hasSuffix("/pointer.json") }) else { return nil }
                return deletes([key], String(key.dropFirst(root.count)))
            case 3:
                guard let roamingID = roamingID(pick(2)) else { return nil }
                let epoch = pick(2) == 0 ? RoamingObjectKey.lastEpoch - 1 : UInt64(pick(9) + 2)
                let key = RoamingTests.key(RoamingObjectKey.keyProtector(roamingID, epoch: epoch))
                guard fake.object(at: key) == nil else { return nil }
                return puts(Data("{}".utf8), at: key, "{}")
            default:
                guard let chain = storeChain(), let (key, data) = pick(wire.protectors),
                    let place = RoamingObjectKey.keyProtectorPlace(String(key.dropFirst(root.count))),
                    let protector = try? RoamingKeyProtector(json: data),
                    (try? protector.accept(in: chain, at: place.roamingID, epoch: place.epoch)) != nil
                else { return nil }
                return puts(data, at: key, "the key protector of roster \(protector.roster)")
            }
        }

        // Anyone with the store's credential puts one object where a Mac reads one, or deletes the one there.
        private func plant() -> Action? {
            let rosters = UInt64(storedRosters().count)
            let machine = roamingID(pick(2))
            let relative: String?
            switch pick(7) {
            case 0: relative = RoamingObjectKey.roster(UInt64(pick(Int(rosters))) + 1)
            case 1: relative = RoamingObjectKey.roster(rosters + UInt64(pick(3)) + 1)
            case 2: relative = RoamingObjectKey.store
            case 3: relative = RoamingObjectKey.request(ids[pick(3)])
            case 4: relative = machine.map { RoamingObjectKey.pointer($0) }
            case 5: relative = machine.map { RoamingObjectKey.keyProtector($0, epoch: UInt64(pick(9) + 2)) }
            default: relative = machine.map { RoamingObjectKey.keyProtector($0, epoch: RoamingObjectKey.lastEpoch) }
            }
            guard let relative else { return nil }
            let key = RoamingTests.key(relative)
            let shape = pick(4) == 0 ? nil : pick(RoamingPlantedObjectTests.Shape.allCases)
            let other = relative == RoamingObjectKey.store ? RoamingObjectKey.roster(1) : RoamingObjectKey.store
            let another = wire.object(at: RoamingTests.key(other)) ?? Data()
            guard shape != nil || fake.object(at: key) != nil else { return nil }
            let what = shape.map { "puts \($0) at" } ?? "deletes"
            return Action(title: "someone \(what) \(relative)") { [wire] in
                await wire.turn()
                wire.plant(at: key) { fake in
                    if let shape { shape.put(in: fake, at: key, another: another) } else { fake.delete(at: key) }
                }
                return "ok"
            }
        }

        // Someone with the store's credential puts back an older pointer they saw.
        private func putPointerBack(_ machine: Int? = nil) -> Action? {
            let machine = machine ?? pick(2)
            guard let roamingID = roamingID(machine) else { return nil }
            let key = RoamingMachineTests.pointerKey(roamingID)
            let landed = wire.pointers(at: key)
            guard landed.count > 1 else { return nil }
            let index = pick(landed.count - 1)
            let older = landed[index]
            return Action(
                title: "someone puts back pointer \(index + 1) of \(landed.count) of \(names[machine])",
                putsBack: (machine, roamingID)
            ) { [wire] in
                await wire.turn()
                wire.plant(at: key) { $0.put(older, at: key) }
                return "ok"
            }
        }

        private func deletePointer(_ machine: Int) -> Action? {
            guard let roamingID = roamingID(machine) else { return nil }
            let key = RoamingMachineTests.pointerKey(roamingID)
            guard fake.object(at: key) != nil else { return nil }
            return Action(title: "someone deletes the pointer of \(names[machine])") { [wire] in
                await wire.turn()
                wire.plant(at: key) { $0.delete(at: key) }
                return "ok"
            }
        }

        private func putBundleBack(_ machine: Int? = nil, on mac: Int? = nil) -> Action? {
            let (machine, mac) = (machine ?? pick(2), mac ?? pick(3))
            guard let roamingID = copy(on: mac, machine)?.roaming?.roamingID else { return nil }
            let older = backups[place(mac, machine), default: []].dropLast()
                .filter { $0.configuration.roaming?.roamingID == roamingID }
            guard let backup = pick(older) else { return nil }
            let (wire, library) = (wire, macs[mac].library)
            return Action(
                machines: [mac], title: "a backup puts back \(name(mac))'s \(names[machine])", restores: (mac, machine)
            ) {
                await wire.turn()
                library.add(backup)
                return "ok"
            }
        }

        private func showStatus(on mac: Int? = nil) -> Action {
            let mac = mac ?? pick(3)
            let asked = macs[mac]
            return Action(machines: [mac], title: "\(name(mac)) shows its status") {
                await Self.ended { try await asked.status() }
            }
        }

        private func joinWithTheRecoveryKey() -> Action? {
            let mac = pick(3)
            let (joining, secret) = (macs[mac], secret)
            return Action(
                stores: [mac], title: "\(name(mac)) joins with the recovery key",
                letsIn: (Array(macs.indices), mac, chains(mac)), joinsWithTheRecoveryKey: mac
            ) {
                await Self.ended { try await joining.join(recoveryKey: secret) }
            }
        }

        // The person let Macs in again: an approve lets in its Mac, and a join with the recovery key, which opens every
        // key protector, takes a chain whose Macs the joining Mac seals what it sent for (ADR-0260 point 7). What went
        // out under a roster of that Mac's chain, or of one the chain replaced, is theirs to read from now on, and is
        // part of the chain it took for the Macs let in after. What went out under another roster, which the Mac never
        // saw, is not.
        private func letIn(
            _ some: some Sequence<Int>, by other: Int, whoseChainsWere before: Set<RosterName>
        ) {
            // A roster whose answer was lost is in the store.
            let stored = storedRosters()
            guard let chain = chain(stored.starts(with: held(other)) ? stored : held(other)) else { return }
            let names = chain.rosters.map(RosterName.init)
            let seen = before.union(chains(other)).union(names)
            let taken = chain.rosters.filter { $0.number == chain.newest.number || !before.contains(RosterName($0)) }
            for index in watches.indices where !watches[index].rosters.isDisjoint(with: seen) {
                watches[index].rosters.formUnion(taken.map(RosterName.init))
                for mac in some where taken.contains(where: { $0.mac(ids[mac]) != nil }) {
                    watches[index].outsiders.remove(ids[mac])
                }
            }
        }

        // The rosters a Mac holds, and those of the chains it replaced until its join ends.
        private func chains(_ mac: Int) -> Set<RosterName> {
            let replaced = macs[mac].records.all.first?.rejoin?.replaced.map(\.rosters) ?? []
            return Set((replaced + [held(mac)]).flatMap { chain($0)?.rosters ?? [] }.map(RosterName.init))
        }

        private func held(_ mac: Int) -> [Data] {
            macs[mac].rosters
        }

        // Until every Mac is on the store's chain: each joins with the recovery key, and when the store's chain readmits a
        // Mac its own removed, the person removes a Mac of the store's chain and it tries again. Each machine's Mac then
        // checkpoints. A fork the person can't end leaves the Macs apart.
        func settle() async {
            fake.resume()
            for mac in macs {
                mac.clock.advance(by: .seconds(121))
            }
            await ticking { await settleAll() }
        }

        private func settleAll() async {
            for _ in 0..<3 {
                for mac in macs {
                    _ = try? await mac.devices()
                }
                let stored = storedRosters()
                let apart = macs.indices.filter {
                    !members().contains($0) || held($0) != stored || unfinished.contains($0)
                }
                if apart.isEmpty { break }
                for mac in apart {
                    let before = chains(mac)
                    var (joined, readmits) = await rejoin(mac)
                    for other in members() where readmits && other != mac {
                        guard let by = members().first(where: { $0 != other }) else { continue }
                        let removed = await outcome { try await self.macs[by].remove(self.macs[other]) }
                        log.append("settle: \(name(by)) removes \(name(other)): \(removed)")
                        (joined, readmits) = await rejoin(mac)
                    }
                    letIn(macs.indices, by: mac, whoseChainsWere: before)
                    if joined == "ok" { unfinished.remove(mac) }
                    log.append("settle: \(name(mac)) joins with the recovery key: \(joined)")
                }
            }
            for mac in macs {
                _ = try? await mac.devices()
            }
            let stored = storedRosters()
            converged = macs.indices.allSatisfy { members().contains($0) && held($0) == stored }
            log.append("settle: \(converged ? "every Mac is on the store's chain" : "the Macs stay apart")")
            // An approve that stopped is run again on its Mac, which seals the key protectors it opens for every Mac.
            for by in members() {
                for other in members() where other != by {
                    let before = chains(by)
                    let approved = await outcome { try await self.macs[by].approve(self.macs[other]) }
                    letIn([other], by: by, whoseChainsWere: before)
                    log.append("settle: \(name(by)) approves \(name(other)) again: \(approved)")
                }
            }
            for machine in machines.indices {
                for mac in holders(machine) {
                    let saved = await outcome { try await self.macs[mac].checkpoint(self.names[machine]) }
                    log.append("settle: \(name(mac)) checkpoints \(names[machine]): \(saved)")
                }
            }
            if converged {
                for machine in machines.indices {
                    for roamingID in roamingIDs(machine) {
                        await goOn(machine, roamingID)
                    }
                }
            }
            observe()
        }

        // No machine stays locked once the credential is changed: a Mac that has it goes on by a checkpoint, by enabling
        // it again when its pointer is gone or doesn't verify, or by a forced move, and another Mac moves it from
        // there. Without a Mac that has it, it is lost with its pointer or the key protector its checkpoints open with.
        private func goOn(_ machine: Int, _ roamingID: String) async {
            let name = names[machine]
            func hasIt(_ mac: Int) -> Bool {
                let roaming = macs[mac].library.machine(machines[machine])?.configuration.roaming
                guard roaming?.roamingID == roamingID else { return false }
                switch standing(mac, machine) {
                case .here, .enabling, .parking, .fork: return true
                case .arriving, .parked, nil: return false
                }
            }
            // The Mac the pointer names comes first, since its move here may wait to go on, unless it ended roaming there.
            let named = takers(machine, roamingID).filter { pointer(roamingID)?.mac == ids[$0] }
            let held =
                named + macs.indices.filter { !named.contains($0) && (hasIt($0) || isMachinesMac($0, roamingID)) }
            // A fork may have seen a checkpoint that a removal lost, above the one the others go on from.
            let isForked = !held.contains { isMachinesMac($0, roamingID) }
            let others = isForked ? takers(machine, roamingID).filter { !held.contains($0) } : []
            var refusals: [String] = []
            for mac in held + others {
                let sender = macs[mac]
                let force = force(roamingID, to: mac)
                var ways: [(String, () async throws -> Void)] = [
                    ("checkpoints", { _ = try await sender.checkpoint(name) }),
                    ("enables", { _ = try await sender.enable(name) }),
                    (
                        "forces",
                        {
                            _ = try await sender.moveHere(roamingID, force: force)
                            _ = try await sender.checkpoint(name)
                        }
                    ),
                ]
                if !held.contains(mac) {
                    ways.removeFirst(2)
                }
                for (way, body) in ways {
                    if way == "forces" { dropKeys(mac, machine, roamingID) }
                    let ended = await outcome(body)
                    log.append("settle: \(self.name(mac)) \(way) \(name): \(ended)")
                    if ended == "ok" {
                        if way == "enables" { restarted.insert(machine) }
                        return await moveOn(machine, from: mac)
                    }
                    refusals.append("\(self.name(mac)) \(way): \(ended)")
                }
            }
            // Gone too when someone put an object where a disable left none, or an older pointer, also once a Mac that
            // never saw the newer one wrote its own after it.
            let key = RoamingMachineTests.pointerKey(roamingID)
            let seen = macs.indices.compactMap { record($0, roamingID)?.pointer?.sequence }.max() ?? 0
            let pointerIsGone =
                fake.object(at: key) == nil || wire.object(at: key) == nil || isPutBack(roamingID)
                || putBack.contains(roamingID) && (pointer(roamingID)?.sequence ?? 0) < seen
            // `pointerLost`: the Mac that has it, or parked it since, is another.
            let wentOn = refusals.contains { $0.contains("took checkpoint") }
            let machinesMacs = wentOn ? [] : held.filter { isMachinesMac($0, roamingID) }
            // A move here that stopped needs the checkpoint it took.
            let needsCheckpoint = !machinesMacs.contains(where: hasIt)
            let canMove = !pointerIsGone || !machinesMacs.isEmpty
            // A disable that stopped deleted the checkpoint's objects before someone put its pointer back.
            let isDamaged = putBack.contains(roamingID) && refusals.contains { $0.contains("is damaged") }
            if !needsCheckpoint || canMove && !keysAreLost(roamingID) && !isDamaged, !refusals.isEmpty {
                problems.append("\(name) stays locked: \(refusals.joined(separator: "; "))")
            }
        }

        private func moveOn(_ machine: Int, from mac: Int) async {
            let name = names[machine]
            guard let roamingID = macs[mac].library.machine(machines[machine])?.configuration.roaming?.roamingID,
                let next = takers(machine, roamingID).first(where: { $0 != mac })
            else { return }
            dropKeys(next, machine, roamingID)
            let parked = await outcome { try await self.macs[mac].park(name) }
            var moved = await outcome { try await self.macs[next].moveHere(roamingID) }
            if moved != "ok" {
                // A move that stopped before ends first.
                moved = await outcome { try await self.macs[next].moveHere(roamingID) }
            }
            // A move here that stopped goes on from the checkpoint it took, which may be gone.
            let taken = record(next, roamingID)?.pointer?.manifest
            let isGone = keysAreLost(roamingID) || taken.map { isLost(checkpoint: $0, of: roamingID) } == true
            if restarted.contains(machine) || putBack.contains(roamingID),
                moved.contains("older than checkpoint") || isGone
            {
                return
            }
            if parked != "ok" || moved != "ok" {
                problems.append("\(self.name(mac)) parks \(name): \(parked), \(self.name(next)) moves it: \(moved)")
            }
        }

        private func isMachinesMac(_ mac: Int, _ roamingID: String) -> Bool {
            guard let record = record(mac, roamingID) else { return false }
            guard let pointer = record.pointer else { return record.enabling }
            return pointer.mac == ids[mac] && pointer.written
        }

        private func record(_ mac: Int, _ roamingID: String) -> RoamingMachineState? {
            macs[mac].records.all.first?.machine(roamingID)
        }

        // The Macs with no copy of the machine, or one that roams as it.
        private func takers(_ machine: Int, _ roamingID: String) -> [Int] {
            macs.indices.filter { mac in
                macs[mac].library.machine(machines[machine]).map {
                    $0.configuration.roaming?.roamingID == roamingID
                } ?? true
            }
        }

        private func keysAreLost(_ roamingID: String) -> Bool {
            let folder = RoamingTests.key(RoamingObjectKey.keyProtectors(roamingID))
            let put = wire.protectors.filter { $0.key.hasPrefix(folder) }
            return put.contains { one in
                let stands = fake.object(at: one.key)
                return !put.contains { $0.key == one.key && $0.data == stands }
                    || stands.flatMap { try? RoamingKeyProtector(json: $0) }.map(isForgotten) ?? false
            }
        }

        // Sealed for a roster that isn't the store's, which only a Mac that held its chain takes: not once the person
        // removed the store there.
        private func isForgotten(_ protector: RoamingKeyProtector) -> Bool {
            let name = RosterName(protector)
            return forgotten.contains(name) && storeChain()?.rosters.map(RosterName.init).contains(name) != true
        }

        private func rejoin(_ mac: Int) async -> (String, readmits: Bool) {
            do {
                _ = try await macs[mac].join(fake, recoveryKey: secret)
                return ("ok", false)
            } catch ServiceError.roaming(.rosterReadmits) {
                return ("it readmits a Mac its chain removed", true)
            } catch {
                return ("\(error)".prefix(90).description, false)
            }
        }

        private func storedRosters() -> [Data] {
            var stored: [Data] = []
            while let data = wire.object(at: RoamingTests.key(RoamingObjectKey.roster(UInt64(stored.count + 1)))) {
                stored.append(data)
            }
            return stored
        }

        // MARK: - Checks

        // What each Mac could open since the last step, and each checkpoint sent since with the Macs outside its roster.
        func observe() {
            for (_, data) in wire.protectors.dropFirst(protectorsRead) {
                protectorsRead += 1
                guard let protector = try? RoamingKeyProtector(json: data) else { continue }
                for (index, keys) in devices.enumerated() {
                    if let key = try? protector.key(kid: keys.recipient.kid, key: keys.agreementKey) {
                        obtained[ids[index], default: []].insert(key)
                    }
                }
            }
            for (index, mac) in macs.enumerated() {
                for (number, machine) in machines.enumerated() {
                    let keys = mac.library.machine(machine)?.keys?.epochs ?? [:]
                    obtained[ids[index], default: []].formUnion(keys.values)
                    let place = place(index, number)
                    for (epoch, key) in keys where local[place]?[epoch].map({ $0 != key }) == true {
                        problems.append("\(place) key of epoch \(epoch) changed")
                    }
                    // A park drops the keys with the TPM's state.
                    local[place] = keys.isEmpty ? nil : keys
                }
            }
            for sent in wire.takeSent() {
                let digest = String(sent.key.split(separator: "/").last ?? "")
                guard let sealed = try? SealedManifest(sent.manifest, digest: digest) else {
                    problems.append("\(name(sent.mac)) sent a manifest that doesn't parse")
                    continue
                }
                let machine = machines.indices.first {
                    copy(on: sent.mac, $0)?.roaming?.roamingID == sealed.roamingID
                }
                contents[digest] = machine.flatMap { version(on: sent.mac, $0) }
                let sender = sent.mac
                let signer = devices[sender].signingKey.publicKey
                let key = obtained[sealed.signer, default: []].first { data in
                    guard let key = MachineKey(data) else { return false }
                    return (try? sealed.opened(manifestKey: key.manifestKey, signerKey: signer, last: .max)) != nil
                }
                let what = "\(name(sender))'s checkpoint in epoch \(sealed.epoch) of \(sealed.roamingID.prefix(8))"
                guard let key else {
                    problems.append("\(what) went out in a key no key protector carried")
                    continue
                }
                if let machine, let version = version(on: sender, machine), let opener = MachineKey(key),
                    let manifest = try? sealed.opened(manifestKey: opener.manifestKey, signerKey: signer, last: .max),
                    manifest.disks.first?.chunks != chunks(of: disk(version), by: opener, size: manifest.chunkSize)
                {
                    problems.append("\(what) names other chunks than its disks \(version)")
                }
                let roster = chain(sent.taken.rosters)?.newest
                let place = RoamingTests.key(RoamingObjectKey.keyProtector(sealed.roamingID, epoch: sealed.epoch))
                let protector = sent.taken.protectors[place].flatMap { try? RoamingKeyProtector(json: $0) }
                for (index, keys) in devices.enumerated() where roster?.mac(ids[index]) != nil {
                    if (try? protector?.key(kid: keys.recipient.kid, key: keys.agreementKey)) != key {
                        problems.append("\(name(index)), in the roster, doesn't open \(what)")
                    }
                }
                watches.append(
                    (what, key, Set(roster.map { [RosterName($0)] } ?? []), Set(ids.filter { roster?.mac($0) == nil })))
            }
        }

        func check() -> String? {
            if let problem = problems.first { return problem }
            if log.last?.contains("has used up its keys") == true { return "a machine has used up its keys" }
            for watch in watches {
                for outsider in watch.outsiders.sorted() where obtained[outsider]?.contains(watch.key) == true {
                    let index = ids.firstIndex(of: outsider) ?? 0
                    return "\(name(index)), outside the roster, holds the key of \(watch.what)"
                }
            }
            return nil
        }

        // Each Mac of the store's roster opens every checkpoint whose key protector is still there.
        func checkOpened() -> String? {
            guard let chain = storeChain() else { return "the store's rosters don't verify" }
            let root = RoamingTests.prefix + "/"
            for key in fake.keys where key.contains("/manifests/") {
                let digest = String(key.split(separator: "/").last ?? "")
                guard let data = fake.object(at: key), let sealed = try? SealedManifest(data, digest: digest) else {
                    continue
                }
                let place = root + RoamingObjectKey.keyProtector(sealed.roamingID, epoch: sealed.epoch)
                guard !wire.isPlanted(place), let found = fake.object(at: place),
                    let protector = try? RoamingKeyProtector(json: found)
                else { continue }
                let accepted = (try? protector.accept(in: chain, at: sealed.roamingID, epoch: sealed.epoch)) != nil
                guard accepted || !isForgotten(protector) else { continue }
                for mac in members() {
                    let keys = devices[mac]
                    guard accepted, (try? protector.key(kid: keys.recipient.kid, key: keys.agreementKey)) != nil else {
                        return "\(name(mac)) doesn't open epoch \(sealed.epoch) of \(sealed.roamingID.prefix(8)), "
                            + "which a checkpoint went out in"
                    }
                }
            }
            return nil
        }
    }
}

extension RoamingTests.Mac {
    // Adds the store first where a removal stopped before it was added again.
    @discardableResult
    func join(_ fake: FakeS3, recoveryKey: Data) async throws -> RoamingJoin {
        if records.all.isEmpty { _ = try await add(fake) }
        return try await join(recoveryKey: recoveryKey)
    }

    // As its record has them, in the one store these tests give it.
    var rosters: [Data] {
        records.all.first?.rosters ?? []
    }
}

private final class IDs: Sendable {
    private let random: Mutex<RoamingModelTests.SeededRandom>

    init(_ random: RoamingModelTests.SeededRandom) {
        self.random = Mutex(random)
    }

    func next() -> String {
        random.withLock { $0.bytes(RoamingIDs.size).hexText }
    }
}
