import Foundation
import OSMatesDomain
import OSMatesTesting
import Testing

@testable import OSMatesImages

// A .pvm folder's config.pvs (ADR-0117 point 3).
@Suite struct PVSFileTests {
    @Test func readsWhatTheImportUses() throws {
        let file = try #require(
            PVSFile(
                ImportFixtures.pvs(
                    name: "R&amp;D", cpus: "4", memoryMiB: "6144",
                    disks: [
                        .init("a.hdd", interface: 0), .init("b.hdd", interface: 1), .init("c.hdd", interface: 255),
                    ],
                    boot: [])))
        #expect(file.name == "R&D" && file.cpuCount == 4 && file.memorySize == 6 << 30)
        #expect(file.macAddress == MACAddress("00:1c:42:ab:12:cd"))
        #expect(file.disks.map(\.file) == ["a.hdd", "b.hdd", "c.hdd"])
        #expect(file.disks.map(\.controller) == [.ide, .scsi, nil])
    }

    @Test func theBootOrderComesFirstAndADisabledDiskNotAtAll() throws {
        let disks: [ImportFixtures.PVSDisk] = [
            .init("a.hdd"), .init("b.hdd", isEnabled: false), .init("c.hdd"), .init(""), .init("e.hdd"),
        ]
        let file = try #require(PVSFile(ImportFixtures.pvs(disks: disks, boot: [1, 4, 2, 4, 9])))
        #expect(file.disks.map(\.file) == ["e.hdd", "c.hdd", "a.hdd"])
    }

    // A person's notes run long, and they say nothing of the machine.
    @Test func longTextElsewhereIsSkipped() throws {
        let notes = String(repeating: "note ", count: 2000)
        #expect(try #require(PVSFile(ImportFixtures.pvs(notes: notes))).cpuCount == 6)
        #expect(try #require(PVSFile(ImportFixtures.pvs(name: notes))).name == nil)
    }

    @Test(arguments: ["010000000001", "001C42AB12", "00:1C:42:AB:12:CD", "001C42AB12CG"])
    func anAddressThatIsNoCardsIsAbsent(address: String) throws {
        #expect(try #require(PVSFile(ImportFixtures.pvs(macAddresses: [address]))).macAddress == nil)
    }

    @Test func aFileThatDoesNotReadIsNil() {
        let whole = ImportFixtures.pvs()
        let deep = String(repeating: "<a>", count: 40) + String(repeating: "</a>", count: 40)
        #expect(PVSFile(whole.prefix(200)) == nil)
        #expect(PVSFile(ImportFixtures.pvs(doctype: true)) == nil)
        #expect(PVSFile(Data(deep.utf8)) == nil)
        #expect(PVSFile(whole + Data(repeating: 0x20, count: 1 << 20)) == nil)
    }
}
