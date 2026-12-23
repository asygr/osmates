import Foundation
import OSMatesDomain
import OSMatesTesting
import Testing

@testable import OSMatesStorage

// A move outlives osmatesd, or its machine stays on no Mac (ADR-0272).
@Suite struct FileMachineMoveStoreTests {
    @Test func aMoveOutlivesItsWriter() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "osmates-moves-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(try FileMachineMoveStore(folder: folder).moves().isEmpty)
        var move = MachineMove(
            job: JobID(), send: MachineSend(machine: "dev", mac: "mac-2", macName: "MacBook", volume: "Backup"),
            step: .takingBack, createdAt: Date(timeIntervalSince1970: 2_000_000_000))
        (move.store, move.roamingID, move.arrival) = ("home", "r1", "arrival-1")
        move.problem = Explanation(problem: "The MacBook has no room.", kind: .temporary)
        try FileMachineMoveStore(folder: folder).save([move])
        #expect(try FileMachineMoveStore(folder: folder).moves() == [move])
        let file = folder.appending(path: "moves.json").path
        let mode = try FileManager.default.attributesOfItem(atPath: file)[.posixPermissions] as? Int
        #expect(mode.map { $0 & 0o077 } == 0, "only its owner reads it")
        try FileMachineMoveStore(folder: folder).save([])
        #expect(try FileMachineMoveStore(folder: folder).moves().isEmpty)
    }
}
