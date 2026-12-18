import CryptoKit
import Foundation

// What seals a machine's TPM state: its tpmKey, and its identifier, which a copy into another machine changes.
public struct TPMSeal: Sendable {
    public let key: SymmetricKey
    public let machine: VirtualMachineID

    public init(key: SymmetricKey, machine: VirtualMachineID) {
        self.key = key
        self.machine = machine
    }

    public init(_ key: MachineKey, machine: VirtualMachineID) {
        self.init(key: key.tpmKey, machine: machine)
    }
}

// A TPM state file (ADR-0051 point 4, ADR-0260 point 16). Version 2: `OSMTPM`, a zero byte, 2, the logical name's length
// in a byte and the name, then AES-GCM's nonce, ciphertext and tag with tpmKey, whose associated data is the header and
// the machine's identifier. The logical name is libtpms's, never the path, so a snapshot's copy opens too. Version 1,
// libtpms's blob after its length and SHA-256, is read only to seal it.
public enum TPMStateFile {
    // libtpms's permanent state is about 6 KiB, and its NV memory at most 173 KiB.
    public static let maximumSize = 1 << 20
    public static let permanentName = "permall"
    // The volatile state in a suspension's and a memory snapshot's machine.plist.
    public static let volatileName = "volatile"
    static let magic = Data("OSMTPM".utf8) + [0x00]
    static let plainHeaderSize = 48

    public enum Problem: Error, Hashable, Sendable {
        case short(Int)
        case foreign
        case version(UInt8)
        case length(named: UInt64, found: Int)
        case digest
        case tooLarge(Int)
        case otherName(String)
        // Not sealed with this machine's key and identifier, or changed since.
        case unopened

        public var reason: String {
            switch self {
            case .short(let size): "it has \(size) bytes, fewer than OSMates' header"
            case .foreign: "it does not begin with OSMates' header"
            case .version(let version): "its header names version \(version), which this OSMates doesn't read"
            case .length(let named, let found): "its header names \(named) bytes of state, and \(found) follow"
            case .digest: "its state does not have the SHA-256 its header names"
            case .tooLarge(let size): "it has \(size) bytes, more than a TPM's state takes"
            case .otherName(let name): "it holds the state named \(name)"
            case .unopened: "it doesn't open with the machine's key"
            }
        }
    }

    // The file's version, once it begins with OSMates' header.
    public static func version(of file: Data) -> UInt8? {
        let file = Data(file)
        guard file.count > magic.count, file.prefix(magic.count) == magic else { return nil }
        return file[magic.count]
    }

    public static func sealed(_ blob: Data, named name: String, with seal: TPMSeal) throws -> Data {
        let header = try header(named: name)
        let box = try AES.GCM.seal(blob, using: seal.key, authenticating: associatedData(header, seal))
        return header + box.nonce + box.ciphertext + box.tag
    }

    public static func opened(_ file: Data, named name: String, with seal: TPMSeal) throws(Problem) -> Data {
        let file = Data(file)
        guard file.count <= maximumSize else { throw .tooLarge(file.count) }
        guard let version = version(of: file) else {
            throw file.count < magic.count + 2 ? .short(file.count) : .foreign
        }
        guard version == 2 else { throw .version(version) }
        let nameStart = magic.count + 2
        guard file.count >= nameStart else { throw .short(file.count) }
        let nameEnd = nameStart + Int(file[magic.count + 1])
        guard file.count >= nameEnd + 12 + 16 else { throw .short(file.count) }
        let found = String(decoding: file[nameStart..<nameEnd], as: UTF8.self)
        guard found == name else { throw .otherName(found) }
        guard
            let box = try? AES.GCM.SealedBox(
                nonce: AES.GCM.Nonce(data: file[nameEnd..<(nameEnd + 12)]),
                ciphertext: file[(nameEnd + 12)..<(file.count - 16)], tag: file.suffix(16)),
            let blob = try? AES.GCM.open(
                box, using: seal.key, authenticating: associatedData(file.prefix(nameEnd), seal))
        else { throw .unopened }
        return blob
    }

    // A version 1 file's blob.
    public static func plain(_ file: Data) throws(Problem) -> Data {
        let file = Data(file)
        guard file.count <= maximumSize else { throw .tooLarge(file.count) }
        guard file.count >= plainHeaderSize else { throw .short(file.count) }
        guard file.prefix(magic.count) == magic else { throw .foreign }
        guard file[magic.count] == 1 else { throw .version(file[magic.count]) }
        let named = file[8..<16].reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        let blob = file.subdata(in: plainHeaderSize..<file.count)
        guard named == UInt64(blob.count) else { throw .length(named: named, found: blob.count) }
        guard Data(SHA256.hash(data: blob)) == file.subdata(in: 16..<plainHeaderSize) else { throw .digest }
        return blob
    }

    // An earlier build's file, which only tests write now.
    public static func plainFile(_ blob: Data) -> Data {
        var file = magic + [0x01]
        withUnsafeBytes(of: UInt64(blob.count).littleEndian) { file.append(contentsOf: $0) }
        file.append(contentsOf: SHA256.hash(data: blob))
        return file + blob
    }

    // libtpms's state file `tpm2-00.<name>`, as swtpm names it; nil for another file.
    public static func logicalName(ofFile file: String) -> String? {
        let prefix = "tpm2-00."
        guard file.hasPrefix(prefix), file.count > prefix.count, !file.hasSuffix(".new") else { return nil }
        return String(file.dropFirst(prefix.count))
    }

    public static func fileName(_ name: String) -> String {
        "tpm2-00.\(name)"
    }

    private static func header(named name: String) throws -> Data {
        let bytes = Data(name.utf8)
        guard !bytes.isEmpty, bytes.count <= Int(UInt8.max) else { throw Problem.otherName(name) }
        return magic + [0x02, UInt8(bytes.count)] + bytes
    }

    private static func associatedData(_ header: Data, _ seal: TPMSeal) -> Data {
        AssociatedData.joined([header, withUnsafeBytes(of: seal.machine.rawValue.uuid) { Data($0) }])
    }
}

// The volatile state in a saved memory's machine.plist, which the engine's saved TPM keeps under `volatileState` in
// whichever device holds it.
extension TPMStateFile {
    public static let volatileKey = "volatileState"

    public static func volatileStates(in tree: Any) -> (plain: Int, sealed: Int) {
        var counts = (plain: 0, sealed: 0)
        _ = mappingVolatileStates(in: tree) { state in
            if version(of: state) == 2 { counts.sealed += 1 } else { counts.plain += 1 }
            return nil
        }
        return counts
    }

    // The same tree with each volatile state `transform` gives another for; nil keeps it.
    public static func mappingVolatileStates(in tree: Any, _ transform: (Data) throws -> Data?) rethrows -> Any {
        switch tree {
        case let dictionary as [String: Any]:
            try dictionary.reduce(into: [String: Any]()) { mapped, entry in
                if entry.key == volatileKey, let state = entry.value as? Data {
                    mapped[entry.key] = try transform(state) ?? state
                } else {
                    mapped[entry.key] = try mappingVolatileStates(in: entry.value, transform)
                }
            }
        case let array as [Any]:
            try array.map { try mappingVolatileStates(in: $0, transform) }
        default:
            tree
        }
    }
}
