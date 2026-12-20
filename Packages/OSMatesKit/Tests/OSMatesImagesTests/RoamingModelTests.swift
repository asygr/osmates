import CryptoKit
import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesTesting
import Synchronization
import Testing

@testable import OSMatesImages

// Random runs over three Macs and two machines, one for each seed: checkpoints, approvals, removals, parks, moves
// forced or not, enables and disables, a removed Mac's deletions with the store's credential and the forks they lead
// to, joins with the recovery key, and a stop at any request of any of them. After every step each Mac of the roster a
// checkpoint went out under opens it, no Mac outside that roster holds its key, and no Mac's key of an epoch changes.
// Once every Mac joined the store's chain again, each one opens every checkpoint (ADR-0260 points 7 and 15).
//
// A seed replays its run: it makes every ID, device key and choice. Only what CryptoKit draws differs, the machine keys,
// the nonces and the signatures, and with them the names that hash one: manifests, files and chunks.
@Suite(.timeLimit(.minutes(1))) struct RoamingModelTests {
    // Seeds that catch each of the epoch rules undone, one at a time. `make test-roaming-model` runs a range of its own.
    static let seeds = swept ?? [1, 14, 19, 33, 43, 54, 73, 84]

    // OSMATES_ROAMING_SEEDS, a first and a last seed such as 1-200, or one seed to replay.
    static let swept: [UInt64]? = {
        guard let text = ProcessInfo.processInfo.environment["OSMATES_ROAMING_SEEDS"] else { return nil }
        let ends = text.split(separator: "-").compactMap { UInt64($0) }
        guard let first = ends.first, let last = ends.last, first <= last else { return nil }
        return Array(first...last)
    }()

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

    final class Run {
        typealias Mac = RoamingTests.Mac

        static let steps = 24

        var random: SeededRandom
        let fake = FakeS3()
        let macs: [Mac]
        let devices: [DeviceKeys]
        let ids: [String]
        let secret: Data
        let names = ["box", "dev"]
        var machines: [VirtualMachineID] = []
        private(set) var log: [String] = []

        // Each key a Mac, by device ID, could ever open: from a key protector put in the store, or its own.
        var obtained: [String: Set<Data>] = [:]
        // Each checkpoint's key with the roster it went out under and the Macs outside it, until the person lets one in
        // again to a chain with that roster.
        var watches: [(what: String, key: Data, roster: Data?, outsiders: Set<String>)] = []
        var requestsRead = 0
        var local: [String: [UInt64: Data]] = [:]
        var problems: [String] = []
        // Every Mac on the store's chain after `settle()`.
        private(set) var converged = false

        init(seed: UInt64) async throws {
            var random = SeededRandom(state: seed)
            let roamingIDs = Mutex(SeededRandom(state: random.next()))
            devices = try (0..<3).map { _ in try random.deviceKeys() }
            macs = zip(["Studio", "Air", "Mini"], devices).map { name, keys in
                Mac(name, keys: FakeDeviceKeyStore(keys)) { roamingIDs.withLock { $0.bytes(RoamingIDs.size).hexText } }
            }
            ids = devices.map(\.deviceID.hexText)
            secret = random.bytes(32)
            self.random = random
            try await RoamingTests.made(fake, by: macs[0], secret: secret)
            try await RoamingTests.joined(macs[1], fake, approvedBy: macs[0])
            try await RoamingTests.joined(macs[2], fake, approvedBy: macs[0])
            for (index, name) in names.enumerated() {
                let id = try self.random.machineID()
                machines.append(RoamingMachineTests.linux(name, on: macs[index], chunks: [UInt8(index + 1)], id: id))
                _ = try await macs[index].enable(name)
                await quiet()
            }
            observe()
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
            let kind = pick(100)
            let stop = pick(4) == 0 ? (after: pick(40), committing: pick(2) == 0) : nil
            let stopped = stop.map { " (stops after \($0.after)\($0.committing ? ", applied" : ""))" } ?? ""
            if let stop {
                fake.stop(after: stop.after, committing: stop.committing)
            }
            // The two minutes after a forced move pass once its Mac waits for them, and no DELETE's deadline does.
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
            let line: String
            switch kind {
            case 0..<25: line = await checkpoint()
            case 25..<32: line = await park()
            case 32..<42: line = await move(forced: false)
            case 42..<52: line = await move(forced: true)
            case 52..<57: line = await enable()
            case 57..<61: line = await disable()
            case 61..<69: line = await approve()
            case 69..<77: line = await remove()
            case 77..<89: line = await attack()
            default: line = await joinWithTheRecoveryKey()
            }
            fake.resume()
            log.append("\(log.count + 1). \(line)\(stopped)")
            observe()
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

        private func name(_ mac: Int) -> String {
            ["Studio", "Air", "Mini"][mac]
        }

        // Its history job ends before the next operation, whose requests would otherwise race the job's.
        private func outcome<T>(_ body: () async throws -> T) async -> String {
            let outcome = await ended(body)
            await quiet()
            return outcome
        }

        private func ended<T>(_ body: () async throws -> T) async -> String {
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
            let named = Set(macs.compactMap { $0.library.machine(machines[machine])?.configuration.roaming?.roamingID })
            let sorted = named.sorted()
            return sorted.first { fake.object(at: RoamingMachineTests.pointerKey($0)) != nil } ?? sorted.first
        }

        private func storeChain() -> RosterChain? {
            try? RoamingTests.chain(fake)
        }

        private func members() -> [Int] {
            guard let newest = storeChain()?.newest else { return [] }
            return macs.indices.filter { newest.mac(ids[$0]) != nil }
        }

        private func checkpoint() async -> String {
            let machine = pick(2)
            guard let mac = pick(holders(machine)) else { return "no Mac has \(names[machine]) to checkpoint" }
            let fill = UInt8(pick(200) + 1)
            macs[mac].library.change(machines[machine]) { $0.disks["disk.img"] = RoamingMachineTests.disk([fill]) }
            return "\(name(mac)) checkpoints \(names[machine]): "
                + (await outcome { try await self.macs[mac].checkpoint(self.names[machine]) })
        }

        private func park() async -> String {
            let machine = pick(2)
            guard let mac = pick(holders(machine)) else { return "no Mac has \(names[machine]) to park" }
            return "\(name(mac)) parks \(names[machine]): "
                + (await outcome { try await self.macs[mac].park(self.names[machine]) })
        }

        private func move(forced: Bool) async -> String {
            let machine = pick(2)
            let mac = pick(3)
            guard let roamingID = roamingID(machine) else { return "no roamingID for \(names[machine])" }
            var force: RoamingPointer.Force?
            if forced {
                if let chain = storeChain(), let data = fake.object(at: RoamingMachineTests.pointerKey(roamingID)),
                    let pointer = try? SignedRoamingPointer(json: data).accept(in: chain, roamingID: roamingID)
                {
                    force = RoamingPointer.Force(mac: pointer.mac ?? ids[mac], sequence: pointer.sequence)
                } else {
                    force = RoamingPointer.Force(mac: ids[mac], sequence: 0)
                }
            }
            return "\(name(mac)) \(forced ? "forces" : "moves") \(names[machine]) here: "
                + (await outcome { try await self.macs[mac].moveHere(roamingID, force: force) })
        }

        private func enable() async -> String {
            let machine = pick(2)
            let candidates = macs.indices.filter { index in
                guard let bundle = macs[index].library.machine(machines[machine]) else { return false }
                return bundle.configuration.roaming == nil || bundle.configuration.roaming?.mac == ids[index]
            }
            guard let mac = pick(candidates) else { return "no Mac to enable \(names[machine])" }
            return "\(name(mac)) enables \(names[machine]): "
                + (await outcome { try await self.macs[mac].enable(self.names[machine]) })
        }

        private func disable() async -> String {
            let machine = pick(2)
            guard let mac = pick(holders(machine)) else { return "no Mac has \(names[machine]) to disable" }
            let here = pick(4) == 0
            return "\(name(mac)) disables \(names[machine])\(here ? " here" : ""): "
                + (await outcome {
                    try await self.macs[mac].machine(.disable(machine: self.names[machine], local: here))
                })
        }

        private func approve() async -> String {
            let inside = members()
            guard let mac = pick(macs.indices.filter { !inside.contains($0) }), let by = pick(inside) else {
                return "no Mac to approve"
            }
            let before = chains(by)
            let asked = await outcome { try await self.macs[mac].join() }
            let approved = await outcome { try await self.macs[by].approve(self.macs[mac]) }
            letIn([mac], by: by, whoseChainsWere: before)
            return "\(name(mac)) asks to join: \(asked); \(name(by)) approves it: \(approved)"
        }

        private func remove() async -> String {
            let inside = members()
            guard let mac = pick(inside), let by = pick(inside.filter { $0 != mac }) else { return "no Mac to remove" }
            return "\(name(by)) removes \(name(mac)): "
                + (await outcome { try await self.macs[by].remove(self.macs[mac]) })
        }

        // A Mac outside the roster still holds the store's credential: it deletes rosters from one on, a key protector or
        // a pointer.
        private func attack() async -> String {
            let inside = members()
            guard let mac = pick(macs.indices.filter { !inside.contains($0) }) else { return "no removed Mac" }
            let root = RoamingTests.prefix + "/"
            switch pick(3) {
            case 0:
                let numbered = fake.keys.compactMap { key in
                    RoamingObjectKey.rosterNumber(String(key.dropFirst(root.count))).map { (key, $0) }
                }
                guard let top = numbered.map(\.1).max(), top > 1 else {
                    return "\(name(mac)) finds no roster to delete"
                }
                let from = UInt64(pick(Int(top - 1))) + 2
                for (key, number) in numbered where number >= from {
                    fake.delete(at: key)
                }
                return "\(name(mac)) deletes rosters \(from) to \(top)"
            case 1:
                let protectors = fake.keys.filter { $0.contains("/keys/") }
                guard let key = pick(protectors) else { return "\(name(mac)) finds no key protector" }
                fake.delete(at: key)
                return "\(name(mac)) deletes \(key.dropFirst(root.count))"
            default:
                let pointers = fake.keys.filter { $0.hasSuffix("/pointer.json") }
                guard let key = pick(pointers) else { return "\(name(mac)) finds no pointer" }
                fake.delete(at: key)
                return "\(name(mac)) deletes \(key.dropFirst(root.count))"
            }
        }

        private func joinWithTheRecoveryKey() async -> String {
            let mac = pick(3)
            let before = chains(mac)
            let joined = await outcome { try await self.macs[mac].join(recoveryKey: self.secret) }
            letIn(macs.indices, by: mac, whoseChainsWere: before)
            return "\(name(mac)) joins with the recovery key: \(joined)"
        }

        // The person let Macs in again: an approve lets in its Mac, and a join with the recovery key, which opens every
        // key protector, takes a chain whose Macs the joining Mac seals what it sent for (ADR-0260 point 7). What went
        // out under a roster of that Mac's chain, or of one the chain replaced, is theirs to read from now on. What went
        // out under another roster, which the Mac never saw, is not.
        private func letIn(_ some: some Sequence<Int>, by other: Int, whoseChainsWere before: Set<Data>) {
            guard let newest = (try? RosterChain(bytes: held(other)))?.newest else { return }
            let seen = before.union(chains(other))
            for index in watches.indices where watches[index].roster.map(seen.contains) ?? true {
                for mac in some where newest.mac(ids[mac]) != nil {
                    watches[index].outsiders.remove(ids[mac])
                }
            }
        }

        // The rosters a Mac holds, and those of the chains it replaced until its join ends.
        private func chains(_ mac: Int) -> Set<Data> {
            let replaced = macs[mac].records.all.first?.rejoin?.replaced ?? []
            return Set(held(mac)).union(replaced.flatMap(\.rosters))
        }

        private func held(_ mac: Int) -> [Data] {
            macs[mac].records.all.first?.rosters ?? []
        }

        // Until every Mac is on the store's chain: each joins with the recovery key, and when the store's chain readmits a
        // Mac its own removed, the person removes a Mac of the store's chain and it tries again. Each machine's Mac then
        // checkpoints. A fork the person can't end leaves the Macs apart.
        func settle() async {
            fake.resume()
            for mac in macs {
                mac.clock.advance(by: .seconds(121))
            }
            for _ in 0..<3 {
                for mac in macs {
                    _ = try? await mac.devices()
                }
                let stored = storedRosters()
                let apart = macs.indices.filter { !members().contains($0) || held($0) != stored }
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
                    log.append("settle: \(name(mac)) joins with the recovery key: \(joined)")
                }
            }
            for mac in macs {
                _ = try? await mac.devices()
            }
            let stored = storedRosters()
            converged = macs.indices.allSatisfy { members().contains($0) && held($0) == stored }
            log.append("settle: \(converged ? "every Mac is on the store's chain" : "the Macs stay apart")")
            // An approve run again seals the key protectors again, as after one that stopped.
            if let by = members().first {
                for other in members() where other != by {
                    let approved = await outcome { try await self.macs[by].approve(self.macs[other]) }
                    log.append("settle: \(name(by)) approves \(name(other)) again: \(approved)")
                }
            }
            for machine in machines.indices {
                for mac in holders(machine) {
                    let saved = await outcome { try await self.macs[mac].checkpoint(self.names[machine]) }
                    log.append("settle: \(name(mac)) checkpoints \(names[machine]): \(saved)")
                }
            }
            observe()
        }

        private func rejoin(_ mac: Int) async -> (String, readmits: Bool) {
            do {
                _ = try await macs[mac].join(recoveryKey: secret)
                return ("ok", false)
            } catch ServiceError.roaming(.rosterReadmits) {
                return ("it readmits a Mac its chain removed", true)
            } catch {
                return ("\(error)".prefix(90).description, false)
            }
        }

        private func storedRosters() -> [Data] {
            var stored: [Data] = []
            while let data = fake.object(at: RoamingTests.key(RoamingObjectKey.roster(UInt64(stored.count + 1)))) {
                stored.append(data)
            }
            return stored
        }

        // MARK: - Checks

        // What each Mac could open since the last step, and each checkpoint sent since with the Macs outside its roster.
        func observe() {
            let requests = fake.requests
            let since = requests[requestsRead...]
            requestsRead = requests.count
            for request in since where request.method == "PUT" && request.path.contains("/keys/") {
                guard let protector = try? RoamingKeyProtector(json: request.body) else { continue }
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
                    let place = "\(name(index))'s \(names[number])"
                    for (epoch, key) in keys where local[place]?[epoch].map({ $0 != key }) == true {
                        problems.append("\(place) key of epoch \(epoch) changed")
                    }
                    // A park drops the keys with the TPM's state.
                    local[place] = keys.isEmpty ? nil : keys
                }
            }
            for request in since where request.method == "PUT" && request.path.contains("/manifests/") {
                let digest = String(request.path.split(separator: "/").last ?? "")
                guard let sealed = try? SealedManifest(request.body, digest: digest),
                    let sender = ids.firstIndex(of: sealed.signer)
                else { continue }
                let signer = devices[sender].signingKey.publicKey
                let key = obtained[sealed.signer, default: []].first { data in
                    guard let key = MachineKey(data) else { return false }
                    return (try? sealed.opened(manifestKey: key.manifestKey, signerKey: signer)) != nil
                }
                let what = "\(name(sender))'s checkpoint in epoch \(sealed.epoch) of \(sealed.roamingID.prefix(8))"
                guard let key else {
                    problems.append("\(what) went out in a key no key protector carried")
                    continue
                }
                let roster = (try? RosterChain(bytes: held(sender)))?.newest
                let place = RoamingTests.key(RoamingObjectKey.keyProtector(sealed.roamingID, epoch: sealed.epoch))
                let protector = fake.object(at: place).flatMap { try? RoamingKeyProtector(json: $0) }
                for (index, keys) in devices.enumerated() where roster?.mac(ids[index]) != nil {
                    if (try? protector?.key(kid: keys.recipient.kid, key: keys.agreementKey)) != key {
                        problems.append("\(name(index)), in the roster, doesn't open \(what)")
                    }
                }
                watches.append((what, key, held(sender).last, Set(ids.filter { roster?.mac($0) == nil })))
            }
        }

        func check() -> String? {
            if let problem = problems.first { return problem }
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
                guard let data = fake.object(at: key), let sealed = try? SealedManifest(data, digest: digest),
                    let found = fake.object(
                        at: root + RoamingObjectKey.keyProtector(sealed.roamingID, epoch: sealed.epoch))
                else { continue }
                let protector = try? RoamingKeyProtector(json: found)
                let accepted = (try? protector?.accept(in: chain, at: sealed.roamingID, epoch: sealed.epoch)) != nil
                for mac in members() {
                    let keys = devices[mac]
                    guard accepted, (try? protector?.key(kid: keys.recipient.kid, key: keys.agreementKey)) != nil else {
                        return "\(name(mac)) doesn't open epoch \(sealed.epoch) of \(sealed.roamingID.prefix(8)), "
                            + "which a checkpoint went out in"
                    }
                }
            }
            return nil
        }
    }
}
