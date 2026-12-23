import Foundation

// SHA-256 of the DER SubjectPublicKeyInfo of a Mac's TLS key.
public struct KeyPin: Hashable, Sendable, Codable {
    public var sha256: Data

    public init(sha256: Data) {
        self.sha256 = sha256
    }
}

// What this device keeps of a Mac.
public struct PairedMac: Hashable, Sendable, Codable, Identifiable {
    // The thumbprint of the Mac's signing key.
    public var id: String
    // This device's, as that Mac knows it.
    public var deviceID: String
    public var name: String
    public var pin: KeyPin
    // Both in X9.63 form: what signs the Mac's questions, and what opens this device's answers.
    public var signingKey: Data
    public var sealingKey: Data
    public var addresses: [MacAddress]
    // Where it answered last.
    public var lastAddress: MacAddress?
    public var appVersion: String?

    public init(
        id: String, deviceID: String, name: String, pin: KeyPin, signingKey: Data, sealingKey: Data,
        addresses: [MacAddress], lastAddress: MacAddress? = nil, appVersion: String? = nil
    ) {
        self.id = id
        self.deviceID = deviceID
        self.name = name
        self.pin = pin
        self.signingKey = signingKey
        self.sealingKey = sealingKey
        self.addresses = addresses
        self.lastAddress = lastAddress
        self.appVersion = appVersion
    }
}

// What a Mac says of itself after every connect.
public struct MacDetails: Hashable, Sendable {
    public var name: String
    public var model: String?
    public var macOSVersion: String
    public var appVersion: String
    public var addresses: [MacAddress]
    public var capabilities: Set<MacCapability>

    public init(
        name: String, model: String? = nil, macOSVersion: String, appVersion: String, addresses: [MacAddress],
        capabilities: Set<MacCapability> = []
    ) {
        self.name = name
        self.model = model
        self.macOSVersion = macOSVersion
        self.appVersion = appVersion
        self.addresses = addresses
        self.capabilities = capabilities
    }
}
