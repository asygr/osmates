import Foundation
import OSMatesDomain

// A .hdd folder's DiskDescriptor.xml by QEMU's interop document of the disk descriptor, from an untrusted file within
// the bounds of ADR-0117: the disk's size, its one storage's images, and the snapshot chain from the top to the root.
// The root element's name is neither read nor written.
struct DiskDescriptorXML: Equatable {
    enum ImageType: Equatable {
        case plain
        case expanding
    }

    struct Image: Equatable {
        var type: ImageType
        var file: String
    }

    static let fileName = "DiskDescriptor.xml"
    static let mostImages = 256
    static let deepestChain = 256
    static let predefinedTop = UUID(uuidString: "5FBAABE3-6958-40FF-92A7-860E329AAB41")
    static let backup = UUID(uuidString: "704718E1-2314-44C8-9087-D78ED36B0F4E")
    static let none = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))

    var size: UInt64
    var blockSize: UInt32
    // Top first.
    var chain: [Image]
    // Every image's, in the chain or not.
    var files: [String]
    var encrypted: Bool

    init(_ data: Data) throws(ImportProblem) {
        let reader = Reader()
        guard reader.read(data) else { throw .malformed(.diskDescriptor) }
        guard reader.storages == 1 else {
            throw reader.storages > 1 ? .unsupported(.splitStorage) : .malformed(.diskDescriptor)
        }
        guard reader.padding == 0 else { throw .unsupported(.paddedImage) }
        guard let sectors = reader.diskSize, sectors > 0, sectors <= SparseFileWriter.largestDisk / 512 else {
            throw reader.diskSize.map { .tooLarge($0 &* 512) } ?? .malformed(.diskDescriptor)
        }
        guard reader.start == 0, reader.end == sectors, let blockSize = reader.blockSize,
            (1...ExpandingImage.largestCluster).contains(blockSize)
        else { throw .malformed(.diskDescriptor) }
        var images: [UUID: Image] = [:]
        for image in reader.images {
            guard let guid = image.guid, let file = image.file, !file.isEmpty, images[guid] == nil else {
                throw .malformed(.diskDescriptor)
            }
            let type: ImageType
            switch image.type {
            case "Plain": type = .plain
            case "Compressed": type = .expanding
            default: throw .malformed(.diskDescriptor)
            }
            images[guid] = Image(type: type, file: file)
        }
        var parents: [UUID: UUID] = [:]
        for shot in reader.shots {
            guard let guid = shot.guid, let parent = shot.parent, parents[guid] == nil else {
                throw .malformed(.diskDescriptor)
            }
            parents[guid] = parent
        }
        let top: UUID
        if let named = reader.topGUID {
            top = named
        } else if let predefined = Self.predefinedTop, images[predefined] != nil {
            top = predefined
        } else if images.count == 1, let only = images.keys.first {
            top = only
        } else {
            throw .malformed(.diskDescriptor)
        }
        guard top != Self.backup else { throw .malformed(.diskDescriptor) }
        var chain: [Image] = []
        var seen: Set<UUID> = []
        var current = top
        while current != Self.none {
            guard seen.insert(current).inserted, chain.count < Self.deepestChain, let image = images[current] else {
                throw .malformed(.chain)
            }
            chain.append(image)
            guard let parent = parents[current] else {
                guard parents.isEmpty, images.count == 1 else { throw .malformed(.chain) }
                break
            }
            current = parent
        }
        size = sectors * 512
        self.blockSize = blockSize
        self.chain = chain
        files = images.values.map(\.file)
        encrypted = reader.encrypted
    }

    // Keeps only what the chain needs.
    private final class Reader: BoundedXMLReader {
        struct PartialImage {
            var guid: UUID?
            var type: String?
            var file: String?
        }

        struct PartialShot {
            var guid: UUID?
            var parent: UUID?
        }

        var diskSize: UInt64?
        var padding: UInt64 = 0
        var start: UInt64?
        var end: UInt64?
        var blockSize: UInt32?
        var storages = 0
        var images: [PartialImage] = []
        var shots: [PartialShot] = []
        var topGUID: UUID?
        var encrypted = false

        override func began(_ inside: [String]) -> Bool {
            switch inside {
            case ["StorageData", "Storage"]: storages += 1
            case ["StorageData", "Storage", "Image"]: images.append(PartialImage())
            case ["Snapshots", "Shot"]: shots.append(PartialShot())
            default: break
            }
            return images.count <= DiskDescriptorXML.mostImages && shots.count <= DiskDescriptorXML.mostImages
        }

        override func ended(_ inside: [String], _ value: String) {
            let number = value.isASCIIDigits() ? UInt64(value) : nil
            if inside.count >= 2, inside[0] == "Disk_Parameters", inside[1] == "Encryption", !value.isEmpty,
                Self.guid(value) != DiskDescriptorXML.none
            {
                encrypted = true
            }
            switch inside {
            case ["Disk_Parameters", "Disk_size"]: diskSize = number
            case ["Disk_Parameters", "Padding"]: padding = number ?? 1
            case ["StorageData", "Storage", "Start"]: start = number
            case ["StorageData", "Storage", "End"]: end = number
            case ["StorageData", "Storage", "Blocksize"]: blockSize = number.flatMap { UInt32(exactly: $0) }
            case ["StorageData", "Storage", "Image", "GUID"]: setImage { $0.guid = Self.guid(value) }
            case ["StorageData", "Storage", "Image", "Type"]: setImage { $0.type = value }
            case ["StorageData", "Storage", "Image", "File"]: setImage { $0.file = value }
            case ["Snapshots", "TopGUID"]: topGUID = Self.guid(value)
            case ["Snapshots", "Shot", "GUID"]: setShot { $0.guid = Self.guid(value) }
            case ["Snapshots", "Shot", "ParentGUID"]: setShot { $0.parent = Self.guid(value) }
            default: break
            }
        }

        private func setImage(_ change: (inout PartialImage) -> Void) {
            guard !images.isEmpty else { return }
            change(&images[images.count - 1])
        }

        private func setShot(_ change: (inout PartialShot) -> Void) {
            guard !shots.isEmpty else { return }
            change(&shots[shots.count - 1])
        }

        // A GUID in braces.
        static func guid(_ text: String) -> UUID? {
            guard text.count == 38, text.first == "{", text.last == "}" else { return nil }
            return UUID(uuidString: String(text.dropFirst().dropLast()))
        }
    }
}
