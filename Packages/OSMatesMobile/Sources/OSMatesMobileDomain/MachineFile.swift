import Foundation

// The folders of a machine's account this app starts from.
public enum HomeFolder: String, Hashable, Sendable, CaseIterable {
    case downloads, desktop, documents, home
}

// A folder of a machine, or a file in it, by the names from a home folder on.
public struct MachinePlace: Hashable, Sendable {
    public var folder: HomeFolder
    public var names: [String]

    public init(_ folder: HomeFolder, _ names: [String] = []) {
        self.folder = folder
        self.names = names
    }

    public var path: String { names.joined(separator: "/") }

    public func appending(_ name: String) -> MachinePlace { MachinePlace(folder, names + [name]) }
}

public struct MachineFile: Hashable, Sendable, Identifiable {
    public enum Kind: Hashable, Sendable {
        case file, folder
        // It leads out of the home folder, or nowhere.
        case link
        case other(String)
    }

    public var name: String
    public var kind: Kind
    public var sizeBytes: Int64?
    public var modifiedAt: Date?

    public var id: String { name }

    public init(name: String, kind: Kind, sizeBytes: Int64? = nil, modifiedAt: Date? = nil) {
        self.name = name
        self.kind = kind
        self.sizeBytes = sizeBytes
        self.modifiedAt = modifiedAt
    }
}

public struct MachineFilePage: Hashable, Sendable {
    public var files: [MachineFile]
    // Nil on the last page.
    public var next: String?

    public init(_ files: [MachineFile], next: String? = nil) {
        self.files = files
        self.next = next
    }
}

// How far a file has come.
public struct TransferProgress: Hashable, Sendable {
    public var bytes: Int64
    // Nil when the Mac didn't say.
    public var total: Int64?
    // Names the version of a file that is on its way here, to go on with the same one.
    public var tag: String?

    public init(bytes: Int64 = 0, total: Int64? = nil, tag: String? = nil) {
        self.bytes = bytes
        self.total = total
        self.tag = tag
    }

    // Nil while there is no telling.
    public var fraction: Double? {
        guard let total else { return nil }
        return total == 0 ? 1 : min(1, Double(bytes) / Double(total))
    }
}

public enum TransferFailure: Error, Hashable, Sendable {
    case mac(MacFailure)
    // On this device.
    case noSpace
    // The file the person chose can't be read, or the one that arrives can't be written.
    case fileUnavailable
}
