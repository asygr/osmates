import CryptoKit
import Foundation

// A file on its way between a device and a machine (docs/remote-protocol.md, Files). A transfer has an ID of its own,
// since a download's bytes follow the end of its request.
public enum DeviceFileCall: Codable, Hashable, Sendable {
    public struct Place: Codable, Hashable, Sendable {
        public var machine: String
        public var folder: HomeFolder
        public var path: String

        public init(machine: String, folder: HomeFolder, path: String) {
            self.machine = machine
            self.folder = folder
            self.path = path
        }
    }

    case openDownload(Place, run: UUID)
    case read(UUID, offset: UInt64, length: Int)
    // `size` as the client said it, which not every one does.
    case openUpload(Place, name: String, size: UInt64?, run: UUID)
    case write(UUID, offset: UInt64, data: Data)
    case finish(UUID)
    // Read whole, given up or broken. What an upload wrote so far goes.
    case close(UUID)
}

public enum DeviceFileReply: Codable, Hashable, Sendable {
    case download(DeviceDownload)
    case data(Data)
    case upload(UUID)
    case file(HomeFile)
    case done
}

public struct DeviceDownload: Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var size: UInt64
    // Changes when the file does.
    public var version: String

    public init(id: UUID, name: String, size: UInt64, version: String) {
        self.id = id
        self.name = name
        self.size = size
        self.version = version
    }
}

// What a device needs for its own SSH connection to a machine, whose stream the helper carries.
public struct DeviceTerminal: Codable, Hashable, Sendable {
    public var id: UUID
    public var userName: String
    public var hostName: String?
    // The only ones the device may take.
    public var hostKeys: [String]

    public init(id: UUID, userName: String, hostName: String?, hostKeys: [String]) {
        self.id = id
        self.userName = userName
        self.hostName = hostName
        self.hostKeys = hostKeys
    }
}

// A line with a device's key that osmatesd put into a machine's account.
public struct DeviceTerminalKey: Codable, Hashable, Sendable {
    public var device: RemoteDeviceID
    public var machine: VirtualMachineID
    public var user: String

    public init(device: RemoteDeviceID, machine: VirtualMachineID, user: String) {
        self.device = device
        self.machine = machine
        self.user = user
    }
}

extension SSHPublicKey {
    // As ssh-keygen -l prints it.
    public var fingerprint: String {
        let digest = Data(SHA256.hash(data: blob)).base64EncodedString()
        return "SHA256:" + digest.prefix { $0 != "=" }
    }
}
