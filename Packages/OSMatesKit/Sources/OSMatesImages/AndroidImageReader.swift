import Darwin
import Foundation
import OSMatesApplication
import OSMatesDomain

// A handed Android image zip read through its descriptor, with pread only, in a child of osmatesd's: the archive, the
// signatures and hashes of its verified boot data, and its sparse images. A fault there fails one inspection or
// creation. The hashtrees inside `super` are the guest's to check, on each read (ADR-0298).
public struct AndroidImageReader: Sendable {
    public static let argument = "--read-android-image"

    // Every image but `super` is held in memory, one at a time.
    static let largestSmallImage: UInt64 = 128 << 20
    static let largestLargeImage: UInt64 = 16 << 30
    static let hashtrees = [
        "odm", "odm_dlkm", "product", "system", "system_dlkm", "system_ext", "vendor", "vendor_dlkm",
    ]

    enum Mode: Sendable {
        case process(URL)
        // The child's work in this process, which tests use.
        case inProcess(trusting: String)
    }

    let mode: Mode
    // What osmatesd allows before it runs its executable: none once an update replaced it (ADR-0093 point 5).
    private let allow: @Sendable () async throws -> Void

    public init(executable: URL, allow: @escaping @Sendable () async throws -> Void = {}) {
        self.init(mode: .process(executable), allow: allow)
    }

    // As the unpacker runs: osmatesd's child, or in the process for a test.
    init(_ unpacker: ImageUnpacker) {
        switch unpacker.mode {
        case .process(let executable): self.init(mode: .process(executable), allow: unpacker.allow)
        case .inProcess: self.init(mode: .inProcess(trusting: AndroidBootData.testKey))
        }
    }

    init(mode: Mode, allow: @escaping @Sendable () async throws -> Void = {}) {
        self.mode = mode
        self.allow = allow
    }

    struct Output: Hashable, Sendable {
        var folder: URL
        // The bytes the images may take on the volume.
        var limit: UInt64
    }

    // A checked image and those of its partitions that are in the folder.
    public struct Unpacked: Codable, Hashable, Sendable {
        public var image: AndroidImage
        public var partitions: Set<AndroidImage.Partition>
    }

    // What the child prints on standard output.
    enum Outcome: Codable, Hashable, Sendable {
        case read(AndroidImageReading, partitions: Set<AndroidImage.Partition>)
        case roomExceeded(needed: UInt64, available: UInt64)
        case volumeFilled(volume: String)
        case failed(String)

        init(_ work: () throws -> Unpacked) {
            do {
                let unpacked = try work()
                self = .read(.image(unpacked.image), partitions: unpacked.partitions)
            } catch let problem as AndroidImageProblem {
                self = .read(.unsuitable(problem), partitions: [])
            } catch let problem as ZIPProblem {
                self = .read(.unsuitable(.archive(problem)), partitions: [])
            } catch ImageError.roomExceeded(let needed, let available) {
                self = .roomExceeded(needed: needed, available: available)
            } catch let filled as VolumeFilled {
                self = .volumeFilled(volume: filled.volume)
            } catch {
                self = .failed(String(describing: error))
            }
        }

        // Throws the problem of a zip that is refused.
        func unpacked() throws -> Unpacked {
            switch self {
            case .read(let reading, let partitions):
                let image = try reading.result()
                guard partitions.isSuperset(of: AndroidImage.Partition.required) else {
                    throw ImageError.androidImageUnread("its reader left out a partition")
                }
                return Unpacked(image: image, partitions: partitions)
            case .roomExceeded(let needed, let available):
                throw ImageError.roomExceeded(needed: needed, available: available)
            case .volumeFilled(let volume): throw VolumeFilled(volume: volume)
            case .failed(let reason): throw ImageError.androidImageUnread(reason)
            }
        }
    }

    // MARK: - The parent

    // Checks the whole zip and writes nothing.
    public func read(_ input: FileHandle) async throws -> AndroidImageReading {
        do {
            return .image(try await run(input, output: nil).image)
        } catch let problem as AndroidImageProblem {
            return .unsuitable(problem)
        }
    }

    // Checks the zip and writes each partition's image into `folder`, an empty one, as `AndroidImage.Partition`'s
    // `fileName`: raw, its zeros holes. A zip that is refused throws its `AndroidImageProblem`, and any failure deletes
    // the folder.
    public func unpack(_ input: FileHandle, into folder: URL, limit: UInt64) async throws -> Unpacked {
        do {
            return try await run(input, output: Output(folder: folder, limit: limit))
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    private func run(_ input: FileHandle, output: Output?) async throws -> Unpacked {
        switch mode {
        case .process(let executable):
            try await allow()
            let ran = try await ImageChild.run(
                executable, arguments: Self.arguments(output), input: input, name: "the Android image's reader")
            guard let line = ran.line else { throw ImageError.androidImageUnread(ran.failure) }
            guard let outcome = try? JSONDecoder().decode(Outcome.self, from: line) else {
                throw ImageError.androidImageUnread("its reader printed a line OSMates does not take")
            }
            return try outcome.unpacked()
        case .inProcess(let key):
            let box = HandleBox(input)
            return try await onThreadOfItsOwn {
                try Outcome { try Self.image(try ImageInput(box.handle), output: output, trusting: key) }.unpacked()
            }
        }
    }

    private static func arguments(_ output: Output?) -> [String] {
        [argument] + (output.map { ["--output", $0.folder.path, "--limit", String($0.limit)] } ?? [])
    }

    // MARK: - The child

    // `arguments` follow `--read-android-image`. Reads standard input and prints one line; returns the exit status.
    public static func answer(_ arguments: [String]) -> Int32 {
        let outcome = Outcome {
            var output: Output?
            if !arguments.isEmpty {
                guard arguments.count == 4, arguments[0] == "--output", arguments[2] == "--limit",
                    let limit = UInt64(arguments[3])
                else { throw ImageError.androidImageUnread("its reader takes --output and --limit") }
                output = Output(folder: URL(filePath: arguments[1], directoryHint: .isDirectory), limit: limit)
            }
            return try image(
                try ImageInput(FileHandle.standardInput), output: output, trusting: AndroidBootData.testKey)
        }
        guard let line = try? JSONEncoder().encode(outcome) else { return EXIT_FAILURE }
        FileHandle.standardOutput.write(line + Data("\n".utf8))
        guard case .read = outcome else { return EXIT_FAILURE }
        return EXIT_SUCCESS
    }

    static func image(_ input: ImageInput, output: Output?, trusting key: String) throws -> Unpacked {
        let archive = try ZIPReader(input)
        let present = AndroidImage.Partition.allCases.filter { archive.entries[$0.fileName] != nil }
        func refuseMissing(_ needed: Set<AndroidImage.Partition>) throws(AndroidImageProblem) {
            let missing = needed.subtracting(present)
            if let first = AndroidImage.Partition.allCases.first(where: missing.contains) { throw .missing(first) }
        }
        try refuseMissing(AndroidImage.Partition.required)
        var checker = AndroidImageChecker(key: key)
        var room = output?.limit ?? .max
        for partition in present {
            guard let entry = archive.entries[partition.fileName] else { continue }
            // Every name is known once the last metadata image is read.
            if !partition.isMetadata { try refuseMissing(try checker.named()) }
            let writer = try output.map {
                try SparseFileWriter(creating: $0.folder.appending(path: partition.fileName), limit: room)
            }
            switch partition {
            case .super:
                try expand(partition, try archive.source(of: entry), declared: entry.size, to: writer)
            default:
                guard entry.size <= largestSmallImage else { throw AndroidImageProblem.tooLarge(partition) }
                let source = try archive.source(of: entry)
                var image = Data(capacity: Int(entry.size))
                while let piece = try source.read(upTo: 1 << 20) {
                    image.append(piece)
                }
                try checker.check(partition, image)
                if let writer {
                    try writer.write(image, at: 0)
                    try writer.finish(size: UInt64(image.count))
                }
            }
            if let writer {
                room -= min(room, writer.written)
            }
        }
        return Unpacked(image: try checker.image(), partitions: Set(present))
    }

    // Both kinds go to their end, so the zip's checksum holds for them.
    private static func expand(
        _ partition: AndroidImage.Partition, _ source: ByteSource, declared: UInt64, to writer: SparseFileWriter?
    ) throws {
        do {
            if let sparse = try AndroidSparseReader(source, largest: largestLargeImage) {
                try sparse.expand { try writer?.write($0, at: $1) }
                try writer?.finish(size: sparse.size)
                return
            }
        } catch AndroidSparseReader.Failure.tooLarge {
            throw AndroidImageProblem.tooLarge(partition)
        } catch AndroidSparseReader.Failure.damaged, ImageError.truncatedArchive {
            throw AndroidImageProblem.damagedImage(partition)
        }
        guard declared <= largestLargeImage else { throw AndroidImageProblem.tooLarge(partition) }
        var offset: UInt64 = 0
        while let piece = try source.read(upTo: 1 << 20) {
            try writer?.write(piece, at: offset)
            offset += UInt64(piece.count)
        }
        guard offset > 0 else { throw AndroidImageProblem.damagedImage(partition) }
        try writer?.finish(size: offset)
    }
}

extension AndroidImage.Partition {
    // Verified boot data and nothing else.
    fileprivate var isMetadata: Bool {
        [.vbmeta, .vbmetaSystem, .vbmetaSystemDLKM, .vbmetaVendorDLKM].contains(self)
    }
}

// Follows the trust from vbmeta to every other image, which `AndroidImage.Partition`'s order allows in one pass.
struct AndroidImageChecker {
    let key: String
    private var bootData: AndroidBootData?
    private var pageSize: Int?

    init(key: String) {
        self.key = key
    }

    mutating func check(_ partition: AndroidImage.Partition, _ image: Data) throws(AndroidImageProblem) {
        guard var known = bootData else {
            bootData = try AndroidBootData(of: partition, in: image, hasFooter: false, trusting: key)
            return
        }
        let isBootData = partition.isMetadata
        if known.chains.contains(partition.rawValue) {
            let own = try AndroidBootData(of: partition, in: image, hasFooter: !isBootData, trusting: key)
            // A chained image vouches for itself alone.
            guard isBootData || Set(own.hashes.keys) == [partition.rawValue], known.merge(own) else {
                throw .damagedBootData(partition)
            }
            bootData = known
        } else if isBootData {
            throw .notCovered(partition)
        }
        guard !isBootData else { return }
        guard let hash = known.hashes[partition.rawValue] else { throw .notCovered(partition) }
        guard hash.matches(image) else { throw .changed(partition) }
        if partition == .boot {
            pageSize = Self.pageSize(ofKernelIn: image.prefix(Int(hash.size)))
        }
    }

    // The partitions the metadata read so far covers with a hash or a chain, each of which `check` checks.
    func named() throws(AndroidImageProblem) -> Set<AndroidImage.Partition> {
        var named: Set<AndroidImage.Partition> = []
        for name in bootData?.chains.sorted() ?? [] {
            guard let partition = AndroidImage.Partition(rawValue: name), ![.vbmeta, .super].contains(partition)
            else { throw .notChecked(name) }
            named.insert(partition)
        }
        for name in bootData?.hashes.keys.sorted() ?? [] {
            guard let partition = AndroidImage.Partition(rawValue: name), !partition.isMetadata, partition != .super
            else { throw .notChecked(name) }
            named.insert(partition)
        }
        return named
    }

    func image() throws(AndroidImageProblem) -> AndroidImage {
        guard let bootData else { throw .missing(.vbmeta) }
        if let name = AndroidImageReader.hashtrees.first(where: { !bootData.hashtrees.contains($0) }) {
            throw .noHashtree(name)
        }
        if let name = bootData.hashtrees.subtracting(AndroidImageReader.hashtrees).min() { throw .notChecked(name) }
        let properties = bootData.properties
        guard let text = properties["com.android.build.vendor.fingerprint"], let own = Fingerprint(text),
            let patch = properties["com.android.build.system.security_patch"], AndroidImage.isDate(patch)
        else { throw .missingFact }
        guard own.product == AndroidImage.product else { throw .otherProduct(own.product) }
        guard own.type == "userdebug" else { throw .otherBuildType(own.type) }
        guard AndroidImage.apiLevels[own.version] != nil else { throw .unknownVersion(own.version) }
        // Both are yyyy-MM-dd.
        guard patch >= AndroidImage.oldestSecurityPatch else { throw .tooOld(patch) }
        for (name, value) in properties {
            if name.hasSuffix(".fingerprint") {
                guard var other = Fingerprint(value) else { throw .missingFact }
                // The system part is the generic system image's, with a product of its own.
                other.product = own.product
                guard other == own else { throw .mixedBuilds }
            } else if name.hasSuffix(".os_version"), value != own.version {
                throw .mixedBuilds
            }
        }
        return AndroidImage(
            version: own.version, build: own.build, buildID: own.buildID, securityPatch: patch, pageSize: pageSize)
    }

    // brand/product/device:version/ID/build:type/keys
    struct Fingerprint: Equatable {
        var product: String
        var version: String
        var buildID: String
        var build: String
        var type: String

        init?(_ text: String) {
            let parts = text.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 3 else { return nil }
            let names = parts[0].split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            let builds = parts[1].split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            let types = parts[2].split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard names.count == 3, builds.count == 3, types.count == 2,
                (names + builds + types).allSatisfy(AndroidImage.isPlain)
            else { return nil }
            (product, version, buildID, build, type) = (names[1], builds[0], builds[1], builds[2], types[0])
        }
    }

    // Linux's arm64 Image header (Documentation/arch/arm64/booting.rst) behind the boot image's own of 4 KiB; nil for a
    // compressed kernel or one that names no size.
    static func pageSize(ofKernelIn boot: Data) -> Int? {
        let header = [UInt8](boot.prefix(4096 + 64))
        guard header.count == 4096 + 64, header.starts(with: "ANDROID!".utf8),
            header[4096 + 56..<4096 + 60].elementsEqual("ARM\u{64}".utf8)
        else { return nil }
        return [1: 4096, 2: 16384, 3: 65536][LittleEndian.read64(header, 4096 + 24) >> 1 & 3]
    }
}
