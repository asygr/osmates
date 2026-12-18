import CryptoKit
import Foundation
import OSMatesDomain
import OSMatesExpectations
import OSMatesTesting
import Synchronization
import Testing

@testable import OSMatesTPM

// libtpms runs one TPM in a process, so the tests take turns.
@Suite(.serialized, .timeLimit(.minutes(1))) final class TPMTests {
    let directory = FileManager.default.temporaryDirectory.appending(path: "osmates-tpm-\(UUID().uuidString)")
    var permanent: URL { directory.appending(path: "tpm2-00.permall") }
    let seal = TPMSeal(key: SymmetricKey(size: .bits256), machine: VirtualMachineID())

    // TPM2_Startup(TPM_SU_CLEAR), TPM2_GetRandom for 8 bytes, and TPM2_Shutdown(TPM_SU_CLEAR), which saves the state.
    static let startup = Data([0x80, 0x01, 0, 0, 0, 12, 0, 0, 0x01, 0x44, 0, 0])
    static let random = Data([0x80, 0x01, 0, 0, 0, 12, 0, 0, 0x01, 0x7B, 0, 8])
    static let shutdown = Data([0x80, 0x01, 0, 0, 0, 12, 0, 0, 0x01, 0x45, 0, 0])
    static let succeeded = Data([0x80, 0x01, 0, 0, 0, 10, 0, 0, 0, 0])

    deinit {
        chmod(directory.path, 0o755)
        try? FileManager.default.removeItem(at: directory)
    }

    // On a thread of its own, since a save that waits holds the command.
    static func execute(_ command: Data, on tpm: TPM) async -> Data {
        await withCheckedContinuation { continuation in
            Thread.detachNewThread { continuation.resume(returning: tpm.execute(command, locality: 0)) }
        }
    }

    // A TPM that ran and saved its state, released.
    func makeState() throws {
        let tpm = try TPM(state: directory, seal: seal)
        #expect(tpm.execute(Self.startup, locality: 0) == Self.succeeded)
    }

    @Test func startsAnswersAndKeepsItsState() throws {
        let tpm = try TPM(state: directory, seal: seal)
        #expect(tpm.bufferSize == 4096)
        #expect(throws: TPMError.alreadyRunning) { try TPM(state: directory, seal: seal) }

        #expect(tpm.execute(Self.startup, locality: 0) == Self.succeeded)
        let random = tpm.execute(Self.random, locality: 0)
        #expect(random.count == 20)
        #expect(random.prefix(12) == Data([0x80, 0x01, 0, 0, 0, 20, 0, 0, 0, 0, 0, 8]))

        let file = try Data(contentsOf: permanent)
        #expect(file.prefix(16) == Data("OSMTPM".utf8) + [0, 2, 7] + Data("permall".utf8))
        #expect(try TPMStateFile.opened(file, named: "permall", with: seal).count > 1000)
        let mode = try FileManager.default.attributesOfItem(atPath: permanent.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["tpm2-00.permall"])
    }

    @Test func refusesADamagedState() throws {
        try makeState()
        var file = try Data(contentsOf: permanent)
        file[file.count - 100] ^= 0x01
        try file.write(to: permanent)

        let error = #expect(throws: TPMError.self) { try TPM(state: directory, seal: seal) }
        guard case .damagedState(let path, _)? = error else {
            Issue.record("\(String(describing: error))")
            return
        }
        #expect(path == permanent.path)
        let description = error?.description ?? ""
        #expect(description.contains("The TPM's state in \(permanent.path) is damaged"))
        #expect(description.contains("it doesn't open with the machine's key"))
        #expect(description.contains("Revert the machine to a snapshot"))
        #expect(description.contains("give it a new TPM"))
    }

    // Another machine's state, as a copy that wasn't sealed again would be, and an earlier build's plain one.
    @Test func refusesAStateSealedForAnotherMachineOrNotSealed() throws {
        try makeState()
        let state = try TPMStateFile.opened(Data(contentsOf: permanent), named: "permall", with: seal)
        let other = TPMSeal(key: seal.key, machine: VirtualMachineID())
        for (file, reason) in [
            (try TPMStateFile.sealed(state, named: "permall", with: other), "doesn't open"),
            (TPMStateFile.plainFile(state), "version 1"),
        ] {
            try file.write(to: permanent)
            let error = #expect(throws: TPMError.self) { try TPM(state: directory, seal: seal) }
            guard case .damagedState(_, let found)? = error else {
                Issue.record("\(String(describing: error))")
                continue
            }
            #expect(found.contains(reason), "\(found)")
        }
    }

    // _TPM_Init at a platform reset checks the state as the start does (ADR-0051).
    @Test func refusesADamagedStateAtAReset() throws {
        let tpm = try TPM(state: directory, seal: seal)
        #expect(tpm.execute(Self.startup, locality: 0) == Self.succeeded)
        var file = try Data(contentsOf: permanent)
        file[file.count - 100] ^= 0x01
        try file.write(to: permanent)

        let error = #expect(throws: TPMError.self) { try tpm.restart() }
        guard case .damagedState(let path, let reason)? = error else {
            Issue.record("\(String(describing: error))")
            return
        }
        #expect(path == permanent.path)
        #expect(reason.contains("doesn't open"), "\(reason)")
    }

    // A new TPM saves its state while libtpms starts; once that fails, a later TPM in the process still starts.
    @Test func failsToStartWhenItCannotSaveANewState() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #expect(chmod(directory.path, 0o555) == 0)

        #expect(throws: TPMError.unsaved(file: permanent.path, reason: String(cString: strerror(EACCES)))) {
            try TPM(state: directory, seal: seal)
        }
        #expect(!FileManager.default.fileExists(atPath: permanent.path))

        #expect(chmod(directory.path, 0o755) == 0)
        let tpm = try TPM(state: directory, seal: seal)
        #expect(tpm.execute(Self.startup, locality: 0) == Self.succeeded)
    }

    @Test func refusesAStateItCannotRead() throws {
        try makeState()
        #expect(chmod(permanent.path, 0) == 0)

        #expect(throws: TPMError.unreadable(file: permanent.path, reason: String(cString: strerror(EACCES)))) {
            try TPM(state: directory, seal: seal)
        }
    }

    @Test func refusesAStateLibtpmsCannotLoad() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try TPMStateFile.sealed(Data((0..<64).map { _ in UInt8.random(in: 0...255) }), named: "permall", with: seal)
            .write(to: permanent)

        let error = #expect(throws: TPMError.self) { try TPM(state: directory, seal: seal) }
        guard case .damagedState(_, let reason)? = error else {
            Issue.record("\(String(describing: error))")
            return
        }
        #expect(reason.contains("libtpms cannot load it"))
    }

    // What a crash left of a save goes, and the TPM starts from the state saved before it.
    @Test func removesAnUnfinishedSave() throws {
        try makeState()
        let saved = try Data(contentsOf: permanent)
        let unfinished = directory.appending(path: "tpm2-00.permall.new")
        try Data("half".utf8).write(to: unfinished)

        let tpm = try TPM(state: directory, seal: seal)
        #expect(!FileManager.default.fileExists(atPath: unfinished.path))
        #expect(try Data(contentsOf: permanent) == saved)
        #expect(tpm.execute(Self.startup, locality: 0) == Self.succeeded)
    }

    // A save that fails holds its command and says so once, and once more when it went through (ADR-0051).
    @Test func holdsWhileTheStateCannotBeSaved() async throws {
        let reports = Mutex<[TPM.SaveFailure?]>([])
        let tpm = try TPM(state: directory, seal: seal, retryInterval: .milliseconds(20)) { failure in
            reports.withLock { $0.append(failure) }
        }
        #expect(tpm.execute(Self.startup, locality: 0) == Self.succeeded)
        #expect(chmod(directory.path, 0o555) == 0)

        let response = Task { await Self.execute(Self.shutdown, on: tpm) }
        try await eventually(timeout: .seconds(5)) { reports.withLock { !$0.isEmpty } }
        try await Task.sleep(for: .milliseconds(200))
        let failure = try #require(reports.withLock { $0.first } ?? nil)
        #expect(failure.path == permanent.path)
        #expect(failure.code == EACCES && !failure.isVolumeFull)
        #expect(reports.withLock { $0.count } == 1, "said once, however often it tries")

        #expect(chmod(directory.path, 0o755) == 0)
        #expect(await response.value == Self.succeeded)
        #expect(reports.withLock { $0.count } == 2)
        #expect(reports.withLock { $0.last } == .some(nil))
        #expect(try TPMStateFile.opened(Data(contentsOf: permanent), named: "permall", with: seal).count > 1000)
    }

    // The next try is an hour away, past the suite's time limit, so only the stop can end the wait.
    @Test func stopsWaitingWhenStopped() async throws {
        let reports = Mutex(0)
        let tpm = try TPM(state: directory, seal: seal, retryInterval: .seconds(3600)) { _ in
            reports.withLock { $0 += 1 }
        }
        #expect(tpm.execute(Self.startup, locality: 0) == Self.succeeded)
        let saved = try Data(contentsOf: permanent)
        #expect(chmod(directory.path, 0o555) == 0)

        let response = Task { await Self.execute(Self.shutdown, on: tpm) }
        try await eventually(timeout: .seconds(5)) { reports.withLock { $0 } == 1 }
        tpm.stop()
        #expect(await response.value != Self.succeeded)
        #expect(try Data(contentsOf: permanent) == saved, "the last state saved stays")
    }

    // MARK: - Volatile state (ADR-0064)

    // TPM2_PCR_Extend of PCR 16, which locality 0 may extend and reset, with a password session and one SHA-256
    // digest; TPM2_PCR_Read of the same PCR.
    static let extend = Data(
        [0x80, 0x02, 0, 0, 0, 0x41, 0, 0, 0x01, 0x82, 0, 0, 0, 0x10, 0, 0, 0, 9, 0x40, 0, 0, 9, 0, 0, 0, 0, 0]
            + [0, 0, 0, 1, 0, 0x0B] + [UInt8](repeating: 0x5A, count: 32))
    static let read = Data([0x80, 0x01, 0, 0, 0, 0x14, 0, 0, 0x01, 0x7E, 0, 0, 0, 1, 0, 0x0B, 3, 0, 0, 1])

    func pcr16(_ tpm: TPM) -> Data {
        tpm.execute(Self.read, locality: 0).suffix(32)
    }

    // A PCR extended before the save reads the same in the TPM that starts with the saved volatile state, without
    // TPM2_Startup, as a restored guest's does.
    @Test func restoresVolatileState() throws {
        var saved: (volatile: Data, pcr: Data)
        do {
            let tpm = try TPM(state: directory, seal: seal)
            #expect(tpm.execute(Self.startup, locality: 0) == Self.succeeded)
            #expect(tpm.execute(Self.extend, locality: 0).prefix(10) == Data([0x80, 0x02, 0, 0, 0, 0x13, 0, 0, 0, 0]))
            saved = (try tpm.volatileState(), pcr16(tpm))
        }
        #expect(saved.pcr != Data(count: 32))
        let restored = try TPM(state: directory, seal: seal, restoring: saved.volatile)
        #expect(pcr16(restored) == saved.pcr)
    }

    @Test func forgetsVolatileStateAtTheNextReset() throws {
        var volatile: Data
        do {
            let tpm = try TPM(state: directory, seal: seal)
            #expect(tpm.execute(Self.startup, locality: 0) == Self.succeeded)
            _ = tpm.execute(Self.extend, locality: 0)
            volatile = try tpm.volatileState()
        }
        let restored = try TPM(state: directory, seal: seal, restoring: volatile)
        try restored.restart()
        #expect(restored.execute(Self.startup, locality: 0) == Self.succeeded)
        #expect(pcr16(restored) == Data(count: 32), "PCR 16 starts over at a reset")
    }

    @Test func refusesAVolatileStateLibtpmsCannotLoad() throws {
        try makeState()
        let state = try TPMStateFile.sealed(Data(repeating: 0xAB, count: 64), named: "volatile", with: seal)
        let error = #expect(throws: TPMError.self) { try TPM(state: directory, seal: seal, restoring: state) }
        guard case .failed("TPMLIB_SetState", _)? = error else {
            Issue.record("\(String(describing: error))")
            return
        }
    }

    // Sealed as the files are, so another machine's or a changed one doesn't open.
    @Test func sealsTheVolatileState() throws {
        let volatile: Data
        do {
            let tpm = try TPM(state: directory, seal: seal)
            #expect(tpm.execute(Self.startup, locality: 0) == Self.succeeded)
            volatile = try tpm.volatileState()
        }
        #expect(volatile.prefix(17) == Data("OSMTPM".utf8) + [0, 2, 8] + Data("volatile".utf8))
        var changed = volatile
        changed[changed.count - 1] ^= 1
        let reason = TPMStateFile.Problem.unopened.reason
        #expect(throws: TPMError.damagedVolatileState(reason: reason)) {
            try TPM(state: directory, seal: seal, restoring: changed)
        }
        #expect(throws: TPMError.damagedVolatileState(reason: reason)) {
            try TPM(state: directory, seal: TPMSeal(key: seal.key, machine: VirtualMachineID()), restoring: volatile)
        }
        _ = try TPM(state: directory, seal: seal, restoring: volatile)
    }

    // A command with its handles, an empty password for the first of them when `authorized`, and its parameters.
    static func command(_ code: UInt16, _ handles: [UInt32], authorized: Bool = false, _ parameters: [UInt8]) -> Data {
        let password: [UInt8] = [0, 0, 0, 9, 0x40, 0, 0, 9, 0, 0, 0, 0, 0]
        let body = handles.flatMap(bytes) + (authorized ? password : []) + parameters
        return Data([0x80, authorized ? 0x02 : 0x01] + bytes(UInt32(body.count + 10)) + [0, 0] + bytes(code) + body)
    }

    static func bytes(_ value: some FixedWidthInteger) -> [UInt8] {
        withUnsafeBytes(of: value.bigEndian, Array.init)
    }

    func run(_ command: Data, on tpm: TPM) throws -> Data {
        let response = tpm.execute(command, locality: 0)
        try #require(response.count >= 10 && response[6..<10] == Data(count: 4), "\(Array(response))")
        return response.dropFirst(10)
    }

    static let owner: UInt32 = 0x4000_0001
    static let none: UInt32 = 0x4000_0007
    static let key: UInt32 = 0x8100_0001
    static let index: UInt32 = 0x0180_0001
    static let hash: UInt32 = 0x8000_0000
    static let policy: UInt32 = 0x0300_0000

    // Leaves PCR 16, a persistent P-256 key, an NV index, a SHA-256 sequence and a policy session in the TPM.
    func use(_ tpm: TPM) throws {
        _ = try run(Self.startup, on: tpm)
        _ = try run(Self.extend, on: tpm)
        let template: [UInt8] = [
            0, 0x23, 0, 0x0B, 0, 0x03, 0, 0x72, 0, 0, 0, 6, 0, 0x80, 0, 0x43, 0, 0x10, 0, 3, 0, 0x10, 0, 0, 0, 0,
        ]
        let primary = [0, 4, 0, 0, 0, 0, 0, UInt8(template.count)] + template + [0, 0, 0, 0, 0, 0]
        _ = try run(Self.command(0x0131, [Self.owner], authorized: true, primary), on: tpm)
        _ = try run(Self.command(0x0120, [Self.owner, 0x8000_0000], authorized: true, Self.bytes(Self.key)), on: tpm)
        _ = try run(Self.command(0x0165, [], Self.bytes(UInt32(0x8000_0000))), on: tpm)
        let space = [0, 0, 0, 14] + Self.bytes(Self.index) + [0, 0x0B, 0x02, 0x06, 0, 0x06, 0, 0, 0, 8]
        _ = try run(Self.command(0x012A, [Self.owner], authorized: true, space), on: tpm)
        let written = [0, 8] + Array("OSMates.".utf8) + [0, 0]
        _ = try run(Self.command(0x0137, [Self.owner, Self.index], authorized: true, written), on: tpm)
        #expect(try run(Self.command(0x0186, [], [0, 0, 0, 0x0B]), on: tpm) == Data(Self.bytes(Self.hash)))
        _ = try run(Self.command(0x015C, [Self.hash], authorized: true, [0, 3] + Array("abc".utf8)), on: tpm)
        let session = [0, 16] + [UInt8](repeating: 0x11, count: 16) + [0, 0, 1, 0, 0x10, 0, 0x0B]
        #expect(
            try run(Self.command(0x0176, [Self.none, Self.none], session), on: tpm).prefix(4)
                == Data(Self.bytes(Self.policy)))
        _ = try run(Self.command(0x016B, [Self.policy], []), on: tpm)
    }

    // What `use` left, read from a TPM that starts with its state.
    func checkUse(of tpm: TPM) throws {
        #expect(pcr16(tpm) == Data(SHA256.hash(data: Data(count: 32) + Data(repeating: 0x5A, count: 32))))
        let key = try run(Self.command(0x0173, [Self.key], []), on: tpm)
        #expect(key.dropFirst(2).prefix(4) == Data([0, 0x23, 0, 0x0B]), "a P-256 key with a SHA-256 name")
        let read = try run(Self.command(0x014E, [Self.owner, Self.index], authorized: true, [0, 8, 0, 0]), on: tpm)
        #expect(read.dropFirst(6).prefix(8) == Data("OSMates.".utf8))
        let digest = try run(
            Self.command(0x013E, [Self.hash], authorized: true, [0, 0] + Self.bytes(Self.none)), on: tpm)
        #expect(digest.dropFirst(6).prefix(32) == Data(SHA256.hash(data: Data("abc".utf8))))
        let policy = try run(Self.command(0x0189, [Self.policy], []), on: tpm)
        #expect(policy.dropFirst(2) == Data(SHA256.hash(data: Data(count: 32) + Data([0, 0, 1, 0x6B]))))
    }

    @Test func restoresWhatAGuestLeftInTheTPM() throws {
        let volatile: Data
        do {
            let tpm = try TPM(state: directory, seal: seal)
            try use(tpm)
            volatile = try tpm.volatileState()
        }
        try checkUse(of: TPM(state: directory, seal: seal, restoring: volatile))
    }

    // A machine suspended by an earlier OSMates: `use` on libtpms 0.10.2 with OpenSSL 3.5.9, sealed as its first start
    // on this build seals it (ADR-0260 point 16).
    @Test func restoresTheStateOfAnEarlierLibtpms() throws {
        let saved = try #require(Bundle.module.url(forResource: "Fixtures/libtpms-0.10.2", withExtension: nil))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let plain = try TPMStateFile.plain(Data(contentsOf: saved.appending(path: "tpm2-00.permall")))
        try TPMStateFile.sealed(plain, named: TPMStateFile.permanentName, with: seal).write(to: permanent)
        let volatile = try TPMStateFile.sealed(
            Data(contentsOf: saved.appending(path: "volatile")), named: TPMStateFile.volatileName, with: seal)
        try checkUse(of: TPM(state: directory, seal: seal, restoring: volatile))
    }

    // TPM2_GetCapability(TPM_CAP_TPM_PROPERTIES) of TPM_PT_MAX_COMMAND_SIZE and TPM_PT_MAX_RESPONSE_SIZE.
    static let largest = Data([0x80, 0x01, 0, 0, 0, 22, 0, 0, 0x01, 0x7A, 0, 0, 0, 6, 0, 0, 0x01, 0x1E, 0, 0, 0, 2])

    func largest(_ tpm: TPM) -> [UInt32] {
        let response = [UInt8](tpm.execute(Self.largest, locality: 0))
        guard response.count == 35, response.prefix(10) == [0x80, 0x01, 0, 0, 0, 35, 0, 0, 0, 0] else { return [] }
        return [19, 23, 27, 31].map { offset in response[offset..<offset + 4].reduce(0) { $0 << 8 | UInt32($1) } }
    }

    // libtpms keeps the size across TPMLIB_Terminate, so each TPM sets its own (ADR-0105).
    @Test func advertisesItsBufferAsTheLargestCommand() throws {
        do {
            let tpm = try TPM(state: directory, seal: seal, bufferSize: 3968)
            #expect(tpm.bufferSize == 3968)
            #expect(tpm.execute(Self.startup, locality: 0) == Self.succeeded)
            #expect(largest(tpm) == [0x11E, 3968, 0x11F, 3968])
            try tpm.restart()
            #expect(tpm.execute(Self.startup, locality: 0) == Self.succeeded)
            #expect(largest(tpm) == [0x11E, 3968, 0x11F, 3968], "after a reset")
        }
        let tpm = try TPM(state: directory, seal: seal)
        #expect(tpm.bufferSize == 4096)
        #expect(tpm.execute(Self.startup, locality: 0) == Self.succeeded)
        #expect(largest(tpm) == [0x11E, 4096, 0x11F, 4096])
    }
}
