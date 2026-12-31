import Foundation

// Which system an imported boot disk starts, in the survey's order: Windows Boot Manager for Arm, a macOS disk, then an
// arm64 removable-media loader (ADR-0117 point 12, ADR-0147 point 1). The checks read only what EFIBootCheck,
// MacOSBootCheck and GUIDPartitionTable bound.
public enum ImportBootCheck {
    // Keeps the first failure of a read, which the checks may take for a volume they don't know.
    private final class Reads {
        private let read: EFIBootCheck.Read
        private(set) var problem: ImportProblem?

        init(_ read: @escaping EFIBootCheck.Read) {
            self.read = read
        }

        func bytes(_ offset: UInt64, _ count: Int) throws -> Data {
            do {
                return try read(offset, count)
            } catch {
                problem = problem ?? error as? ImportProblem ?? .malformed(.unreadable)
                throw error
            }
        }
    }

    public static func detect(size: UInt64, read: @escaping EFIBootCheck.Read, file: String?) throws(ImportProblem)
        -> ImportedBoot
    {
        let reads = Reads(read)
        do throws(DiskImageProblem) {
            return .windows(try EFIBootCheck.windowsBoot(size: size, read: reads.bytes))
        } catch {
            if let problem = reads.problem { throw problem }
            if case .windowsForMachine(0x8664) = error { throw .x86System(.windows) }
        }
        if let mac = MacOSBootCheck.check(size: size, read: reads.bytes) {
            return .macOS(mac)
        }
        return .linux(try linux(size: size, reads: reads, file: file))
    }

    // One system's check, as a converted ASIF disk whose settings named its system takes it.
    public static func check(
        _ system: GuestOperatingSystem, size: UInt64, read: @escaping EFIBootCheck.Read, file: String?
    ) throws(ImportProblem) -> ImportedBoot {
        let reads = Reads(read)
        switch system {
        case .windows:
            do throws(DiskImageProblem) {
                return .windows(try EFIBootCheck.windowsBoot(size: size, read: reads.bytes))
            } catch {
                throw problem(error, reads: reads, file: file)
            }
        case .macOS:
            guard let mac = MacOSBootCheck.check(size: size, read: reads.bytes) else {
                throw reads.problem ?? .nothingStarts(file: file)
            }
            return .macOS(mac)
        case .linux:
            return .linux(try linux(size: size, reads: reads, file: file))
        case .freeBSD, .android:
            throw .nothingStarts(file: file)
        }
    }

    // ADR-0090 point 8's check, its refusals in the import's words.
    private static func linux(size: UInt64, reads: Reads, file: String?) throws(ImportProblem) -> LinuxBoot {
        do {
            return try EFIBootCheck.check(size: size, read: reads.bytes)
        } catch {
            throw problem(error, reads: reads, file: file)
        }
    }

    private static func problem(_ error: any Error, reads: Reads, file: String?) -> ImportProblem {
        if let problem = reads.problem { return problem }
        return switch error as? DiskImageProblem {
        case .bootEntryOnly?: .linuxBootEntryOnly
        case .x86Only?: .x86System(.linux)
        case .windowsForMachine(0x8664)?: .x86System(.windows)
        case .damagedPrimaryGPT?: .malformed(.partitionTable)
        case .gptFor4096ByteSectors?: .unsupported(.sectorSize)
        default: .nothingStarts(file: file)
        }
    }
}
