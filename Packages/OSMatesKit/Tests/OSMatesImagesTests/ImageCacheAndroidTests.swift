import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesTesting
import Testing

@testable import OSMatesImages

// One checked system disk in the cache for each zip, by its digest (ADR-0299).
@Suite(.timeLimit(.minutes(2))) final class ImageCacheAndroidTests {
    let root = FileManager.default.temporaryDirectory.appending(
        path: "osmates-android-cache-\(UUID().uuidString)", directoryHint: .isDirectory)
    let cache: ImageCache

    init() async throws {
        await AndroidFixture.ready.value
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let folder = root.appending(path: "cache", directoryHint: .isDirectory)
        cache = ImageCache(
            folder: { folder }, unpacker: .inThisProcess,
            androidImageReader: AndroidImageReader(mode: .inProcess(trusting: AndroidFixture.trusted.digest)))
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    private func file(_ data: Data = AndroidFixture.zip(AndroidFixture.whole)) throws -> HandedFile {
        try FakeHandedFiles.make(data, named: "phone.zip")
    }

    private func entries() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: cache.directory.path)
    }

    @Test func keepsOneCheckedDiskForAZip() async throws {
        let first = try await cache.androidSystem(file: try file(), name: "phone.zip", digest: nil, limit: 1 << 30) {
            _ in
        }

        #expect(first.image == AndroidImageReaderTests.facts)
        #expect(try entries() == ["android-sha256-\(first.digest.hex)"])
        let mode = try FileManager.default.attributesOfItem(atPath: first.url.path)[.posixPermissions]
        #expect(mode as? Int == 0o444)
        #expect(await cache.isCached(first.digest))

        let without = try await cache.androidSystem(file: nil, name: "phone.zip", digest: first.digest, limit: 0) {
            _ in
        }
        #expect(without == first, "a resumed creation needs no file")
    }

    // What an update of a machine from the one to the other puts in place.
    @Test func keepsADiskOfItsOwnForABuildWithAnotherLayout() async throws {
        var disks: [AndroidSystemDisk] = []
        for images in [AndroidFixture.withoutFirmware, AndroidFixture.whole] {
            disks.append(
                try await cache.androidSystem(
                    file: try file(AndroidFixture.zip(images)), name: "phone.zip", digest: nil, limit: 1 << 30
                ) { _ in })
        }
        #expect(disks.map(\.image.build) == ["17000000", "17174557"])
        let name = try #require("pvmfw_a".data(using: .utf16LittleEndian))
        let named = try disks.map { try Data(contentsOf: $0.url).prefix(64 << 10).range(of: name) != nil }
        #expect(named == [false, true])
    }

    @Test func leavesNothingOfARefusedZip() async throws {
        var images = AndroidFixture.whole
        images[.boot]?[0] ^= 1
        await #expect(throws: AndroidImageProblem.changed(.boot)) {
            try await cache.androidSystem(
                file: try file(AndroidFixture.zip(images)), name: "phone.zip", digest: nil, limit: 1 << 30
            ) { _ in }
        }
        #expect(try entries().isEmpty)
    }

    @Test func asksForTheFileAgainOnceTheEntryIsGone() async throws {
        let digest = FileDigest(algorithm: .sha256, hex: String(repeating: "a", count: 64))
        await #expect(throws: DiskImageFileNeeded.self) {
            try await cache.androidSystem(file: nil, name: "phone.zip", digest: digest, limit: 1 << 30) { _ in }
        }
    }
}
