import Foundation

// Another Mac that knows this one as its device, over its remote API (docs/remote-protocol.md section 3).
public struct KnownMac: Codable, Hashable, Sendable, Identifiable {
    // The thumbprint of the key it signs with.
    public let id: RemoteDeviceID
    // This Mac's, as that one knows it.
    public var deviceID: RemoteDeviceID
    public var name: String
    // Of its TLS key.
    public var fingerprint: DeviceFingerprint
    // Both in X9.63 form: what signs its questions, and what opens this Mac's answers.
    public var signingKey: Data
    public var sealingKey: Data
    public var addresses: [KnownMacAddress]
    // Where it answered last.
    public var lastAddress: KnownMacAddress?
    public var appVersion: String?
    public var pairedAt: Date

    public init(
        id: RemoteDeviceID, deviceID: RemoteDeviceID, name: String, fingerprint: DeviceFingerprint, signingKey: Data,
        sealingKey: Data, addresses: [KnownMacAddress], lastAddress: KnownMacAddress? = nil,
        appVersion: String? = nil, pairedAt: Date
    ) {
        self.id = id
        self.deviceID = deviceID
        self.name = name
        self.fingerprint = fingerprint
        self.signingKey = signingKey
        self.sealingKey = sealingKey
        self.addresses = addresses
        self.lastAddress = lastAddress
        self.appVersion = appVersion
        self.pairedAt = pairedAt.wholeSeconds
    }

    public var reference: DeviceReference { DeviceReference(id: id, name: name, fingerprint: fingerprint) }

    public static let mostAddresses = 32

    // As pairing and a connection give it, before it is kept.
    public var isKeepable: Bool {
        id.isThumbprint && deviceID.isThumbprint && DeviceName.isSayable(name)
            && (try? JWK(x963: signingKey))?.thumbprint == id.rawValue && (try? JWK(x963: sealingKey)) != nil
            && (1...Self.mostAddresses).contains(addresses.count)
            && (addresses + [lastAddress].compactMap(\.self))
                .allSatisfy(\.isKeepable)
            && (appVersion?.utf8.count ?? 0) <= 64
    }
}

public struct KnownMacAddress: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Hashable, Sendable {
        case localName, localNetwork, vpn, tailnetName, unknown
    }

    public var host: String
    public var port: Int
    public var kind: Kind

    public init(host: String, port: Int, kind: Kind = .unknown) {
        self.host = host
        self.port = port
        self.kind = kind
    }

    // host:port, with IPv6 in brackets.
    public var text: String { host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)" }

    var isKeepable: Bool {
        (1...253).contains(host.utf8.count) && GuestText.printable(host) == host && (1...65_535).contains(port)
    }
}

extension JWK {
    // 0x04, then x and y.
    init(x963 point: Data) throws(JOSE.Problem) {
        guard point.count == 65, point.first == 0x04 else { throw .malformed("the key is not a P-256 point") }
        self.init(point: point.dropFirst())
        _ = try signingKey()
    }
}

public struct KnownMacBook: Codable, Hashable, Sendable {
    public private(set) var macs: [KnownMac]

    public init(macs: [KnownMac] = []) { self.macs = macs }

    // One that is paired again takes its old place.
    public mutating func add(_ mac: KnownMac) {
        if let index = macs.firstIndex(where: { $0.id == mac.id }) { macs[index] = mac } else { macs.append(mac) }
    }

    // What a connection tells of a Mac, never its keys.
    public mutating func update(_ mac: KnownMac) -> Bool {
        guard let index = macs.firstIndex(where: { $0.id == mac.id }) else { return false }
        macs[index].name = mac.name
        macs[index].addresses = mac.addresses
        macs[index].lastAddress = mac.lastAddress
        macs[index].appVersion = mac.appVersion
        return true
    }

    public mutating func remove(_ id: RemoteDeviceID) { macs.removeAll { $0.id == id } }

    // By ID or name.
    public func find(_ name: String) throws(RemoteDeviceProblem) -> KnownMac {
        if let mac = macs.first(where: { $0.id.rawValue == name }) { return mac }
        let found = macs.filter { $0.name == name }
        guard let mac = found.first else { throw .noSuchMac(name) }
        guard found.count == 1 else { throw .ambiguous(name) }
        return mac
    }
}

// The Macs this one can connect to, for the app and the command line.
public struct KnownMacList: Codable, Hashable, Sendable {
    public var sequence: UInt64
    public var macs: [KnownMac]

    public init(sequence: UInt64, macs: [KnownMac]) {
        self.sequence = sequence
        self.macs = macs
    }
}

// What this Mac signs with as a device. The private halves work in its Secure Enclave alone, so the files that hold them
// are worth nothing elsewhere, and the one that confirms works only after the person's Touch ID or password.
public struct MacDeviceKeys: Codable, Hashable, Sendable {
    public struct Key: Codable, Hashable, Sendable {
        // The enclave's own wrapped form.
        public var wrapped: Data
        // In X9.63 form.
        public var publicKey: Data

        public init(wrapped: Data, publicKey: Data) {
            self.wrapped = wrapped
            self.publicKey = publicKey
        }
    }

    public var answer: Key
    // Nil when the Mac's account has no password.
    public var confirmation: Key?

    public init(answer: Key, confirmation: Key? = nil) {
        self.answer = answer
        self.confirmation = confirmation
    }

    public var publicKeys: MacDevicePublicKeys {
        MacDevicePublicKeys(answer: answer.publicKey, confirmation: confirmation?.publicKey)
    }
}

public struct MacDevicePublicKeys: Codable, Hashable, Sendable {
    public var answer: Data
    public var confirmation: Data?

    public init(answer: Data, confirmation: Data? = nil) {
        self.answer = answer
        self.confirmation = confirmation
    }
}

// What a connection to another Mac is for.
public enum KnownMacDial: Codable, Hashable, Sendable {
    // Asks the Mac at an address to pair, and says the six digits.
    case pair(address: String, MacDevicePublicKeys, model: String)
    // The app's requests of the remote API.
    case requests(KnownMac)
    // The WebSocket at the path a view's ticket names.
    case screen(KnownMac, path: String)
    // A program on this Mac over that one's `/mcp`.
    case agent(KnownMac, DeviceMCPHello)
    // One question about a machine this Mac sends there. Its answer is the dial's outcome.
    case arrival(KnownMac, ArrivalAsk)

    public var mac: KnownMac? {
        switch self {
        case .pair: nil
        case .requests(let mac), .screen(let mac, _), .agent(let mac, _), .arrival(let mac, _): mac
        }
    }

    public static let longestPath = 2048
}

public enum ArrivalAsk: Codable, Hashable, Sendable {
    // Whether it takes machines from this one now.
    case isOpen
    case take(MachineArrival, key: UUID)
    case job(String, wait: Duration)
}

public enum ArrivalAnswer: Codable, Hashable, Sendable {
    case open
    case closed
    case job(String)
    case running(JobProgress?)
    case taken
    // It restarted, and no longer knows the job.
    case forgotten
    case failed(Explanation)
}

// What the app and the command line ask of the Macs this one knows.
public enum KnownMacRequest: Codable, Hashable, Sendable {
    public enum Dial: Codable, Hashable, Sendable {
        case pair(address: String)
        case requests(mac: String)
        case screen(mac: String, path: String)
        // The program above the command, which osmatesd finds itself.
        case agent(mac: String)
    }

    case list(after: UInt64?, wait: Duration)
    // Both sides said that the digits are the same.
    case add(KnownMac)
    // What a connection told of it: its name and addresses.
    case update(KnownMac)
    // By ID or name.
    case forget(String)
    // To sign an answer and a confirmation with.
    case keys
    // Its socket is the reply's attachment.
    case connect(Dial)

    public var isChange: Bool {
        switch self {
        // The app keeps this one open by itself, and tries it again every minute while that Mac is off.
        case .connect(.requests): false
        case .add, .forget, .connect: true
        case .list, .update, .keys: false
        }
    }

    // As the trail names it.
    public var name: String {
        switch self {
        case .list: "knownMacs"
        case .add: "addKnownMac"
        case .update: "updateKnownMac"
        case .forget: "forgetKnownMac"
        case .keys: "macDeviceKeys"
        case .connect: "connectKnownMac"
        }
    }
}

public enum KnownMacReply: Codable, Hashable, Sendable {
    case list(KnownMacList)
    case forgotten(DeviceReference)
    case keys(MacDeviceKeys)
    // Nil for one that isn't paired yet.
    case connected(DeviceReference?)
    case done
}
