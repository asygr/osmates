import Foundation
import OSMatesTesting
import Testing

@testable import OSMatesDomain

// A macOS disk is a valid primary GPT of 512-byte blocks with Apple_APFS_ISC and Apple_APFS; the containers are not
// read (ADR-0147 point 1).
@Suite struct MacOSBootCheckTests {
    func check(_ disk: Data) -> MacBoot? {
        MacOSBootCheck.check(size: UInt64(disk.count)) { offset, count in
            disk.subdata(in: Int(offset)..<min(disk.count, Int(offset) + count))
        }
    }

    @Test func findsISCAndContainer() throws {
        let boot = try #require(check(SyntheticDisk.macOSDisk()))
        #expect(boot.container == 2 && boot.firstLBA == 2112 && boot.blocks == 2048 && boot.hasRecovery)
        #expect(boot.partitionGUID == SyntheticDisk.fixedUUID(2))
    }

    @Test func refusesWithoutISC() {
        #expect(check(SyntheticDisk.macOSDisk(isc: false)) == nil)
        #expect(check(SyntheticDisk.windowsDisk()) == nil)
        #expect(check(SyntheticDisk.linuxDisk()) == nil)
    }

    @Test func refusesA4096ByteSectorTable() {
        let size = 32 << 20
        var disk = Data(count: size)
        let entries = [
            SyntheticGPT.Entry(type: PartitionType.appleAPFSISC, id: UUID(), first: 6, last: 100),
            SyntheticGPT.Entry(type: PartitionType.appleAPFS, id: UUID(), first: 101, last: 2000),
        ]
        for write in SyntheticGPT.writes(sectorSize: 4096, diskSize: UInt64(size), entries: entries) {
            disk.replaceSubrange(Int(write.offset)..<Int(write.offset) + write.bytes.count, with: write.bytes)
        }
        #expect(check(disk) == nil)
    }

    // A damaged table, 4096-byte sectors and a failed read each say so, not that nothing starts.
    @Test func theImportsCheckSaysWhyADiskDoesNotRead() throws {
        func problem(_ disk: Data, failing: Range<Int>? = nil, with error: any Error = CocoaError(.fileReadUnknown))
            -> ImportProblem?
        {
            do throws(ImportProblem) {
                _ = try ImportBootCheck.detect(
                    size: UInt64(disk.count),
                    read: {
                        let range = Int($0)..<Int($0) + $1
                        if failing?.overlaps(range) == true { throw error }
                        return disk.subdata(in: range)
                    }, file: "disk.img")
                return nil
            } catch {
                return error
            }
        }
        for sound in [SyntheticDisk.windowsDisk(), SyntheticDisk.linuxDisk(), SyntheticDisk.macOSDisk()] {
            var disk = sound
            disk[512 + 30] ^= 0xFF
            #expect(problem(disk) == .malformed(.partitionTable))
        }
        let size = 32 << 20
        var large = Data(count: size)
        let entries = [SyntheticGPT.Entry(type: PartitionType.efiSystem, id: UUID(), first: 6, last: 2000)]
        for write in SyntheticGPT.writes(sectorSize: 4096, diskSize: UInt64(size), entries: entries) {
            large.replaceSubrange(Int(write.offset)..<Int(write.offset) + write.bytes.count, with: write.bytes)
        }
        #expect(problem(large) == .unsupported(.sectorSize))
        // The EFI system partition's start, which the check would skip as a volume it doesn't know.
        let windows = SyntheticDisk.windowsDisk()
        let boot = try EFIBootCheck.windowsBoot(size: UInt64(windows.count)) {
            windows.subdata(in: Int($0)..<Int($0) + $1)
        }
        let volume = Int(boot.firstLBA) * 512..<Int(boot.firstLBA + 1) * 512
        #expect(problem(windows, failing: volume) == .malformed(.unreadable))
        #expect(
            problem(windows, failing: volume, with: ImportProblem.malformed(.grainTable)) == .malformed(.grainTable))
    }

    @Test func refusesADamagedHeader() {
        var disk = SyntheticDisk.macOSDisk()
        disk[512 + 30] ^= 0xFF
        #expect(check(disk) == nil)
        var array = SyntheticDisk.macOSDisk()
        array[1024 + 40] ^= 0xFF
        #expect(check(array) == nil)
    }

    // The survey's order: Windows first, then macOS, then the arm64 removable loader (ADR-0147 point 1).
    @Test func theImportsCheckTellsEachSystem() throws {
        func detect(_ disk: Data) throws(ImportProblem) -> GuestOperatingSystem {
            try ImportBootCheck.detect(
                size: UInt64(disk.count), read: { disk.subdata(in: Int($0)..<Int($0) + $1) }, file: "disk.img"
            ).system
        }
        #expect(try detect(SyntheticDisk.windowsDisk()) == .windows)
        #expect(try detect(SyntheticDisk.macOSDisk()) == .macOS)
        #expect(try detect(SyntheticDisk.linuxDisk()) == .linux)
        #expect(throws: ImportProblem.linuxBootEntryOnly) { try detect(SyntheticDisk.linuxDisk(removable: false)) }
        #expect(throws: ImportProblem.x86System(.linux)) { try detect(SyntheticDisk.linuxDisk(x86: true)) }
        #expect(throws: ImportProblem.x86System(.windows)) { try detect(SyntheticDisk.windowsDisk(machine: 0x8664)) }
        #expect(throws: ImportProblem.nothingStarts(file: "disk.img")) { try detect(Data(count: 4 << 20)) }
        let linux = SyntheticDisk.linuxDisk()
        #expect(throws: ImportProblem.nothingStarts(file: "x")) {
            try ImportBootCheck.check(
                .macOS, size: UInt64(linux.count), read: { linux.subdata(in: Int($0)..<Int($0) + $1) }, file: "x")
        }
    }
}
