import Foundation
import OSMatesDomain
import OSMatesIntegrationSupport

// The release soak's roaming phase: a store in MinIO and a Debian machine on the engine, made for it and gone after,
// one guest at a time (ADR-0118 point 3, ADR-0260 point 18).
final class RoamingSoakRun {
    typealias Plan = ReleaseSoakPlan.Roaming

    let environment: IntegrationEnvironment
    let windows: WindowsRun
    let machine: String
    let store: String
    let container: String
    // MinIO's data and its keys, in the run's folder.
    let data: URL
    let keys: URL
    private(set) var findings: [ReleaseSoakPlan.Finding] = []
    private(set) var notes: [String] = []
    private var port = 0
    private let key = RoamingSoakRun.random(10)
    private let secret = RoamingSoakRun.random(20)

    init(environment: IntegrationEnvironment, windows: WindowsRun, in folder: URL) {
        self.environment = environment
        self.windows = windows
        machine = "\(windows.name)-roaming"
        store = machine
        container = "osmates-\(machine)"
        data = folder.appending(path: "roaming-store", directoryHint: .isDirectory)
        keys = folder.appending(path: "roaming-store.env")
    }

    static func random(_ bytes: Int) -> String {
        (0..<bytes).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max)) }.joined()
    }

    // A step that cannot go on is a finding, and what it made goes all the same.
    func checks() async {
        let started = Date.now
        removes()
        do {
            try startsTheStore()
            try makesTheMachine()
            let taken = try await runs()
            let missed = try environment.auditRecords(since: started).filter {
                $0.op == "roamingMarksMissed" && $0.detail["machine"] == AuditValue(machine)
            }.map(Self.miss)
            let log = try environment.run(
                URL(filePath: "/usr/bin/log"), "show", "--start",
                "@\(Int(started.timeIntervalSince1970.rounded(.down)))",
                "--style", "compact", "--predicate", "subsystem == \"com.osmates.OSMates\" AND category == \"roaming\"")
            let info = NSDictionary(contentsOf: environment.app.appending(path: "Contents/Info.plist"))
            let build = EditionBuild(
                version: info?["CFBundleShortVersionString"] as? String ?? "",
                channel: info?["OSMatesReleaseChannel"] as? String,
                releaseDate: info?["OSMatesReleaseDate"] as? String)
            let every = DiskChanges.comparedEvery(build)
            let judged = Plan.judge(taken, of: machine, comparedEvery: every, log: log, missed: missed)
            findings += judged
            let sequences = taken.compactMap { $0.sequence.map { "\($0)" } }.joined(separator: ", ")
            if every > 1 {
                notes.append(
                    "OSMates \(build.version) compares the marks every \(every)th checkpoint, so \(machine)'s "
                        + "checkpoints \(sequences) were checked for misses alone")
            } else if judged.isEmpty {
                notes.append("\(machine)'s checkpoints \(sequences) on the engine compared every chunk with its marks")
            }
        } catch {
            findings.append(ReleaseSoakPlan.Finding(.roaming, "the check of \(machine) stopped: \(error)"))
        }
        removes()
    }

    static func miss(_ record: AuditRecord) -> Plan.Miss {
        var miss = Plan.Miss(sequence: 0, chunks: "")
        if case .integer(let sequence)? = record.detail["sequence"] {
            miss.sequence = UInt64(clamping: sequence)
        }
        if case .string(let chunks)? = record.detail["chunks"] {
            miss.chunks = chunks
        }
        return miss
    }

    // MARK: - The store

    // On a port Docker picks, reachable from this Mac alone; its keys never reach a command's arguments.
    private func startsTheStore() throws {
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        guard
            FileManager.default.createFile(
                atPath: keys.path, contents: Data("MINIO_ROOT_USER=\(key)\nMINIO_ROOT_PASSWORD=\(secret)\n".utf8),
                attributes: [.posixPermissions: 0o600])
        else { throw UnmetNeed(description: "\(keys.path) could not be written") }
        try docker(
            [
                "run", "-d", "--name", container, "-p", "127.0.0.1::9000", "-v", "\(data.path):/data", "--env-file",
                keys.path, Plan.minio, "server", "/data", "--address", ":9000",
            ], timeout: .seconds(600))
        let published = try docker(["port", container, "9000/tcp"])
        guard let line = published.split(whereSeparator: \.isNewline).first,
            let port = line.split(separator: ":").last.flatMap({ Int($0) })
        else { throw UnmetNeed(description: "docker port \(container) said \(published)") }
        self.port = port
        let health = ["--silent", "--fail", "http://127.0.0.1:\(port)/minio/health/ready"]
        var ready = false
        for _ in 0..<60 where !ready {
            ready = (try? IntegrationEnvironment.run(URL(filePath: "/usr/bin/curl"), health)) != nil
            if !ready { Thread.sleep(forTimeInterval: 1) }
        }
        guard ready else { throw UnmetNeed(description: "MinIO in \(container) was not ready within 60 s") }
        try s3(["-X", "PUT", "http://127.0.0.1:\(port)/\(Plan.bucket)"])
        try IntegrationEnvironment.run(
            environment.cli,
            [
                "roam", "store", "add", store, "--endpoint", "http://127.0.0.1:\(port)", "--region", Plan.region,
                "--bucket", Plan.bucket, "--path-style", "--access-key-id", key,
            ], input: secret + "\n")
    }

    @discardableResult
    private func docker(_ arguments: [String], timeout: Duration = .seconds(120)) throws -> String {
        try IntegrationEnvironment.run(URL(filePath: "/usr/bin/env"), ["docker"] + arguments, timeout: timeout)
    }

    // A request signed with the store's keys, which curl reads from its standard input.
    @discardableResult
    private func s3(_ arguments: [String]) throws -> String {
        try IntegrationEnvironment.run(
            URL(filePath: "/usr/bin/curl"),
            ["--config", "-", "--silent", "--show-error", "--fail", "--aws-sigv4", "aws:amz:\(Plan.region):s3"]
                + arguments, input: "user = \"\(key):\(secret)\"\n", timeout: .seconds(30))
    }

    // MARK: - The machine

    // Stopped, then roaming: its enable reads every chunk.
    private func makesTheMachine() throws {
        let started = ContinuousClock.now
        try IntegrationEnvironment.run(
            environment.cli,
            [
                "vm", "create", machine, "--image", Plan.image, "--engine", "hypervisor", "--memory", Plan.memory,
                "--disk", Plan.disk, "--user", "osmates",
            ], timeout: .seconds(2700))
        try IntegrationEnvironment.run(environment.cli, ["roam", "enable", machine, store], timeout: .seconds(1800))
        notes.append("made \(machine) from \(Plan.image) on the engine in \((ContinuousClock.now - started).seconds) s")
    }

    // The first run writes, takes a checkpoint, writes again and stops cleanly; the second frees all of it.
    private func runs() async throws -> [Plan.Taken] {
        try await windows.startsAlone(machine, ["--no-window", "--wait", "agent"])
        try writes(to: "\(Plan.file)-1")
        try IntegrationEnvironment.run(environment.cli, ["roam", "checkpoint", machine], timeout: .seconds(600))
        let running = try sequence()
        try writes(to: "\(Plan.file)-2")
        let stopped = try await stopsAndCheckpoints()
        try await windows.startsAlone(machine, ["--no-window", "--wait", "agent"])
        _ = try environment.guestOutput(
            machine, "sh", "-c", "rm -f \(Plan.file)-1 \(Plan.file)-2 && sync && fstrim -v /")
        let freed = try await stopsAndCheckpoints()
        return [Plan.Taken(.running, running), Plan.Taken(.stopped, stopped), Plan.Taken(.freed, freed)]
    }

    private func writes(to file: String) throws {
        _ = try environment.guestOutput(
            machine, "sh", "-c", "head -c \(Plan.writtenBytes) /dev/urandom > \(file) && sync")
    }

    private func sequence() throws -> UInt64? {
        let listed = try PublishedJSON.decoder().decode(
            [RoamingMachineStatus].self,
            from: Data(environment.run(environment.cli, "roam", "status", machine, "--json").utf8))
        return listed.first?.sequence
    }

    // The checkpoint at the shutdown, or one asked for where this Mac's setting turned that off.
    private func stopsAndCheckpoints() async throws -> UInt64? {
        let before = try sequence()
        try await environment.stopsAndWaits(machine)
        var after = before
        _ = try await environment.eventually(timeout: Plan.checkpoint, every: .seconds(5)) {
            after = try sequence()
            return after != before
        }
        guard after == before else { return after }
        notes.append("no checkpoint followed \(machine)'s shutdown, so osmates roam checkpoint took it")
        try IntegrationEnvironment.run(environment.cli, ["roam", "checkpoint", machine], timeout: .seconds(600))
        let asked = try sequence()
        return asked == before ? nil : asked
    }

    // MARK: - Removing

    // The machine leaves the store before it goes, then the store leaves this Mac, then MinIO with its data.
    private func removes() {
        if (try? environment.virtualMachines())?.contains(where: { $0.name == machine }) == true {
            if environment.failure(["roam", "disable", machine]) != nil {
                _ = environment.failure(["roam", "disable", machine, "--local", "--yes"])
            }
            environment.delete(machine)
        }
        _ = environment.failure(["roam", "store", "remove", store])
        _ = try? docker(["rm", "-f", container])
        try? FileManager.default.removeItem(at: data)
        try? FileManager.default.removeItem(at: keys)
    }
}
