import CryptoKit
import Foundation

// The remote API's listener as osmates-remoted serves it, from which osmatesd makes codes, digits and addresses.
public struct DeviceListenerReport: Codable, Hashable, Sendable {
    public var key: DeviceTLSKey
    public var port: Int

    public init(key: DeviceTLSKey, port: Int) {
        self.key = key
        self.port = port
    }
}

// The keys osmatesd holds towards devices (docs/remote-protocol.md section 2), and the one that compares requests.
public struct MacRemoteKeys: Sendable {
    // Signs questions, and names the Mac by its thumbprint.
    public let signing: any JOSESigningKey
    // Opens answers.
    public let sealing: any JOSEAgreementKey
    public let requests: SymmetricKey

    public init(signing: any JOSESigningKey, sealing: any JOSEAgreementKey, requests: SymmetricKey) {
        self.signing = signing
        self.sealing = sealing
        self.requests = requests
    }

    public var macID: String { JWK(signing.publicKey).thumbprint }
}

// What the remote API's listener follows, within RemoteHelperState.
public struct DeviceListenerState: Codable, Hashable, Sendable {
    public struct Device: Codable, Hashable, Sendable {
        public var id: RemoteDeviceID
        public var fingerprint: DeviceFingerprint
        public var kind: PairedDevice.Kind

        public init(id: RemoteDeviceID, fingerprint: DeviceFingerprint, kind: PairedDevice.Kind) {
            self.id = id
            self.fingerprint = fingerprint
            self.kind = kind
        }
    }

    // A key whose own pairing it may still read, once the window is closed.
    public struct Pairing: Codable, Hashable, Sendable {
        public var fingerprint: DeviceFingerprint
        public var expiresAt: Date

        public init(fingerprint: DeviceFingerprint, expiresAt: Date) {
            self.fingerprint = fingerprint
            self.expiresAt = expiresAt
        }
    }

    // The thumbprint of the Mac's signing key. Nil until the helper says that it serves.
    public var macID: String?
    public var devices: [Device]
    // Finish a handshake still, to be told that they aren't paired.
    public var removed: [DeviceFingerprint]
    public var windowUntil: Date?
    public var pairing: Pairing?

    public init(
        macID: String? = nil, devices: [Device] = [], removed: [DeviceFingerprint] = [], windowUntil: Date? = nil,
        pairing: Pairing? = nil
    ) {
        self.macID = macID
        self.devices = devices
        self.removed = removed
        self.windowUntil = windowUntil
        self.pairing = pairing
    }
}

// What osmates-remoted asks of osmatesd for the remote API: it carries, and osmatesd decides and keeps.
public enum DeviceCall: Codable, Hashable, Sendable {
    case serving(DeviceListenerReport)
    // A paired device's connection or a browser's session, by an ID the helper gives it.
    case connected(UUID, RemoteDeviceID, address: String)
    case disconnected(UUID)
    // From the User-Agent.
    case uses(RemoteDeviceID, appVersion: String?, systemVersion: String?)

    case begin(DeviceRequest)
    // What a browser's person confirmed a request with, for the passkey and the session that were asked.
    case confirm(PasskeyAssertion, ticket: String, by: RemoteDeviceID, session: UUID)
    case end(UUID, DeviceRequestEnd)
    // Refused before osmatesd was asked, with the contract's code.
    case refused(DeviceRequest, code: String)
    // How many requests of keys this Mac doesn't know were refused since the last count.
    case refusedStrangers(Int)

    case startPairing(DevicePairingRequest, by: DevicePairingDesk.Caller)
    case revealNonce(Data, of: UUID, by: DeviceTLSKey)
    case pairing(UUID, by: DeviceTLSKey, wait: Duration)
    case cancelPairing(UUID, by: DeviceTLSKey)

    case device(RemoteDeviceID)
    // By the ID its request's admission gave.
    case change(DeviceChange, run: UUID)
    // Whose screen it is, asked by osmatesd itself before it opens the machine's.
    case screen(machine: String, run: UUID)
    case mac(RemoteDeviceID?)

    case questions(for: RemoteDeviceID)
    case question(String, for: RemoteDeviceID)
    // A compact JWE as it came, for the question of the request's path.
    case answer(String, to: String, way: RemoteAnswerWay, run: UUID)
    // A browser's, whose request is the proof. The digest is of the question the person was shown.
    case browserAnswer(RemoteDecision, digest: String, to: String, run: UUID)
    case notifications(RemoteDeviceID)

    case machines(MachineRead, by: RemoteDeviceID)
    // By the ID its request's admission gave, once.
    case order(MachineOrder, run: UUID)
    // `by` is asked again with each piece, so a removed device's file stops.
    case files(DeviceFileCall, by: RemoteDeviceID)
    // The connection over the socket that `openTerminal` gave is over.
    case terminalClosed(UUID)
    // What happened after the event of this ID, waiting for something new. Nil starts now.
    case events(after: String?, by: RemoteDeviceID, wait: Duration)
}

// What a device changes about itself. osmatesd takes it once, from the admitted request of its operation, for the device
// that sent that one.
public enum DeviceChange: Codable, Hashable, Sendable {
    case rename(String)
    case remove
    case addWatch(DeviceWatchRequest)
    case removeWatch(RemoteDeviceID)
    // The CloudKit user the device reads questions as. Nil stops them.
    case notify(wanted: Bool, account: String?)

    // As the document names it.
    public var operation: String {
        switch self {
        case .rename: "updateDevice"
        case .remove: "removeDevice"
        case .addWatch: "addWatch"
        case .removeWatch: "removeWatch"
        case .notify: "setNotifications"
        }
    }

    // A Watch is a new device that nobody at the Mac is asked about, so osmatesd takes no other word for this.
    public var needsConfirmation: Bool {
        if case .addWatch = self { true } else { false }
    }
}

public struct DeviceWatchRequest: Codable, Hashable, Sendable {
    public var name: String
    public var model: String?
    public var tlsKey: DeviceTLSKey
    public var keys: PairedDeviceKeys

    public init(name: String, model: String? = nil, tlsKey: DeviceTLSKey, keys: PairedDeviceKeys) {
        self.name = name
        self.model = model
        self.tlsKey = tlsKey
        self.keys = keys
    }
}

public enum DeviceReply: Codable, Hashable, Sendable {
    case done
    case admission(DeviceAdmission)
    // With what the device keeps, once the person allowed it.
    case pairing(DevicePairing, DevicePaired?)
    case device(DeviceListing)
    case mac(MacDescription)
    case viewer(DeviceReference)
    case questions([RemoteQuestionEntry])
    case question(RemoteQuestionEntry)
    case notifications(DeviceNotifications)
    case machines(MachineAnswer)
    case files(DeviceFileReply)
    // Its stream comes beside the reply.
    case terminal(DeviceTerminal)
    case events(ServedEvents)
    case problem(ServedProblem)
    case refused(DeviceRefusalReason)
}

// The iCloud account this Mac writes questions to.
public enum CloudAccount: Codable, Hashable, Sendable {
    // This build has no container, or the account isn't ready.
    case unavailable
    case signedOut
    // SHA-256, in base64url, of the CloudKit user record's name.
    case signedIn(String)
}

// Whether questions reach a device through iCloud, and why not.
public enum DeviceNotifications: Codable, Hashable, Sendable {
    case off, on
    case noAccount, noSealingKey, macUnavailable, macSignedOut, otherAccount, dataDeleted
}

// A device with the Watches it added.
public struct DeviceListing: Codable, Hashable, Sendable {
    public var device: PairedDevice
    public var watches: [PairedDevice]

    public init(device: PairedDevice, watches: [PairedDevice] = []) {
        self.device = device
        self.watches = watches
    }
}

public struct DevicePaired: Codable, Hashable, Sendable {
    public var macID: String
    public var macName: String
    public var signingKey: JWK
    public var sealingKey: JWK
    public var device: DeviceListing

    public init(macID: String, macName: String, signingKey: JWK, sealingKey: JWK, device: DeviceListing) {
        self.macID = macID
        self.macName = macName
        self.signingKey = signingKey
        self.sealingKey = sealingKey
        self.device = device
    }
}

// This Mac as a device reads it.
public struct MacDescription: Codable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var host: MacOutline
    public var addresses: [ReachableAddress]
    public var capabilities: [MacCapability]

    public init(
        id: String, name: String, host: MacOutline, addresses: [ReachableAddress], capabilities: [MacCapability] = []
    ) {
        self.id = id
        self.name = name
        self.host = host
        self.addresses = addresses
        self.capabilities = capabilities
    }
}

// What this Mac does for a device now, by the document's names.
public enum MacCapability: String, Codable, Hashable, Sendable, CaseIterable {
    case createMachines, cloneMachines, snapshots, settings, moves, receiveMachines, files, terminal, clipboard,
        recordings
}

public struct MacOutline: Codable, Hashable, Sendable {
    // As in Mac16,11.
    public var model: String
    public var macOSVersion: String
    public var appVersion: String
    // The most one machine gets.
    public var cpuCount: Int
    public var memorySize: UInt64
    public var runningMacOSMachines: Int
    public var viewsPerMachine: Int
    public var volumes: [MachineVolume]

    public init(
        model: String, macOSVersion: String, appVersion: String, cpuCount: Int, memorySize: UInt64,
        runningMacOSMachines: Int, viewsPerMachine: Int, volumes: [MachineVolume] = []
    ) {
        self.model = model
        self.macOSVersion = macOSVersion
        self.appVersion = appVersion
        self.cpuCount = cpuCount
        self.memorySize = memorySize
        self.runningMacOSMachines = runningMacOSMachines
        self.viewsPerMachine = viewsPerMachine
        self.volumes = volumes
    }
}

// What the Mac app shows and follows: the devices, the window it opened and the question it asks.
public struct PairedDevicesStatus: Codable, Hashable, Sendable {
    public struct Window: Codable, Hashable, Sendable {
        public var method: DevicePairingMethod
        public var expiresAt: Date
        // What the QR code holds, with `scan`.
        public var link: DevicePairingLink?
        // Where the device finds this Mac, the best first.
        public var addresses: [ReachableAddress]
        public var attemptsLeft: Int

        public init(
            method: DevicePairingMethod, expiresAt: Date, link: DevicePairingLink?, addresses: [ReachableAddress],
            attemptsLeft: Int
        ) {
            self.method = method
            self.expiresAt = expiresAt
            self.link = link
            self.addresses = addresses
            self.attemptsLeft = attemptsLeft
        }
    }

    public struct Question: Codable, Hashable, Sendable, Identifiable {
        public var id: UUID
        public var name: String
        public var kind: PairedDevice.Kind
        public var model: String?
        public var address: String
        // Nil for a paired device that asks to replace its keys.
        public var digits: String?
        public var expiresAt: Date

        public init(
            id: UUID, name: String, kind: PairedDevice.Kind, model: String?, address: String, digits: String?,
            expiresAt: Date
        ) {
            self.id = id
            self.name = name
            self.kind = kind
            self.model = model
            self.address = address
            self.digits = digits
            self.expiresAt = expiresAt
        }
    }

    public var sequence: UInt64
    // The remote API's listener is up.
    public var isServed: Bool
    public var devices: [PairedDevice]
    public var window: Window?
    public var question: Question?

    public init(
        sequence: UInt64, isServed: Bool, devices: [PairedDevice] = [], window: Window? = nil,
        question: Question? = nil
    ) {
        self.sequence = sequence
        self.isServed = isServed
        self.devices = devices
        self.window = window
        self.question = question
    }
}

// What a person's answer to a device did, for the trail.
public struct DevicePairingAnswer: Codable, Hashable, Sendable {
    public var device: DeviceReference
    public var isAllowed: Bool
    public var method: DevicePairingMethod
    public var address: String
    // The thumbprints of its other keys.
    public var keys: [String]

    public init(_ request: DevicePairingDesk.Request, isAllowed: Bool) {
        device = request.caller.reference(named: request.asked.name)
        self.isAllowed = isAllowed
        method = request.asked.method
        address = request.caller.address
        keys = request.asked.keys.thumbprints
    }
}
