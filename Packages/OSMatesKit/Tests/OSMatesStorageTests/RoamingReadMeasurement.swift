import Darwin
import Foundation
import OSMatesDomain
import Testing

@testable import OSMatesStorage

// ADR-0260 measurement 8, its hashing part: a checkpoint's full read of a disk image on the path `send` takes, each
// 4 MiB chunk read with SEEK_DATA and its zeros left out, its chunk ID made, and, with OSMATES_ROAMING_READ_SEALS=1,
// each distinct one sealed with LZ4 and AES-GCM as a first checkpoint does. On only where OSMATES_ROAMING_READ_DISK
// names the image, which it opens read-only; it prints its figures, each step's time apart, and checks none.
@Suite struct RoamingReadMeasurement {
    static let disk = ProcessInfo.processInfo.environment["OSMATES_ROAMING_READ_DISK"]
    static let seals = ProcessInfo.processInfo.environment["OSMATES_ROAMING_READ_SEALS"] == "1"

    @Test(.enabled(if: disk != nil), .timeLimit(.minutes(30))) func readsADiskAsACheckpointDoes() throws {
        let path = try #require(Self.disk)
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        try #require(descriptor >= 0)
        defer { close(descriptor) }
        var status = stat()
        try #require(fstat(descriptor, &status) == 0)
        let size = UInt64(status.st_size)
        let allocated = UInt64(status.st_blocks) * 512
        let key = try #require(MachineKey(MachineKey.make()))
        let chunk = RoamingManifest.chunkSize
        let clock = ContinuousClock()
        var (data, zeros, sealed) = (0, 0, UInt64(0))
        var (reading, hashing, sealing) = (Duration.zero, Duration.zero, Duration.zero)
        var seen = Set<ChunkID>()
        let began = clock.now
        for offset in stride(from: UInt64(0), to: size, by: chunk) {
            let length = Int(min(UInt64(chunk), size - offset))
            var bytes: Data?
            reading += try clock.measure {
                bytes = try FileRoamingBundleFiles.data(descriptor, at: offset, length: length, name: path)
            }
            guard let bytes else {
                zeros += 1
                continue
            }
            data += 1
            var id = ChunkID.zero
            hashing += clock.measure { id = key.chunkID(of: bytes) }
            if Self.seals, seen.insert(id).inserted {
                sealing += try clock.measure {
                    sealed += UInt64(try key.sealChunk(bytes, id: id, roamingID: "measurement").count)
                }
            }
        }
        let seconds = Self.seconds(clock.now - began)
        print(
            """
            measurement 8: \(path)
            on \(Self.sysctl("hw.model")), \(Self.sysctl("machdep.cpu.brand_string")), \
            \(Self.number("hw.memsize") >> 30) GiB, \(ProcessInfo.processInfo.operatingSystemVersionString)
            disk \(Self.gigabytes(size)) GB, \(Self.gigabytes(allocated)) GB allocated in \(Self.extents(descriptor, size)) \
            extents of data
            \(data) chunks read, \(zeros) holes or zeros, \(seen.count) sealed to \(Self.gigabytes(sealed)) GB
            \(String(format: "%.1f", seconds)) s, \(String(format: "%.2f", Double(size) / seconds / 1e9)) GB/s of the disk, \
            \(String(format: "%.2f", Double(allocated) / seconds / 1e9)) GB/s of its data
            reading \(String(format: "%.1f", Self.seconds(reading))) s, hashing \
            \(String(format: "%.1f", Self.seconds(hashing))) s, sealing \(String(format: "%.1f", Self.seconds(sealing))) s
            """)
    }

    private static func seconds(_ duration: Duration) -> Double {
        Double(duration / .microseconds(1)) / 1e6
    }

    private static func extents(_ descriptor: Int32, _ size: UInt64) -> Int {
        var count = 0
        var offset = off_t(0)
        while offset < off_t(size) {
            let data = lseek(descriptor, offset, SEEK_DATA)
            guard data >= 0 else { break }
            let hole = lseek(descriptor, data, SEEK_HOLE)
            guard hole > data else { break }
            count += 1
            offset = hole
        }
        return count
    }

    private static func gigabytes(_ bytes: UInt64) -> String {
        String(format: "%.1f", Double(bytes) / 1e9)
    }

    private static func sysctl(_ name: String) -> String {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return "?" }
        var value = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return "?" }
        return String(decoding: value.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func number(_ name: String) -> UInt64 {
        var value: UInt64 = 0
        var size = MemoryLayout<UInt64>.size
        return sysctlbyname(name, &value, &size, nil, 0) == 0 ? value : 0
    }
}
