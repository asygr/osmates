import Foundation

// What the QR code on the Mac holds.
public struct ScannedCode: Hashable, Sendable {
    public var name: String
    public var pin: KeyPin
    public var secret: Data
    public var addresses: [MacAddress]

    public init(name: String, pin: KeyPin, secret: Data, addresses: [MacAddress]) {
        self.name = name
        self.pin = pin
        self.secret = secret
        self.addresses = addresses
    }
}

public enum PairingTarget: Hashable, Sendable {
    case code(ScannedCode)
    case address(MacAddress)
    // A Mac that knows this device already, which has a new key to confirm with.
    case again(PairedMac)
}

public struct DeviceDescription: Hashable, Sendable {
    public enum Kind: Sendable { case iPhone, iPad, appleWatch, mac }

    public var name: String
    public var kind: Kind
    // As in iPhone18,1.
    public var model: String

    public init(name: String, kind: Kind, model: String) {
        self.name = name
        self.kind = kind
        self.model = model
    }
}
