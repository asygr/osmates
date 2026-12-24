import Foundation

// What an Apple Watch tells its iPhone, for the Macs to know it by.
public struct WatchIntroduction: Hashable, Sendable, Codable {
    // The thumbprint of its TLS key.
    public var id: String
    public var name: String
    public var model: String?
    // Public keys, in X9.63 form.
    public var tlsKey: Data
    public var answerKey: Data
    public var sealingKey: Data

    public init(id: String, name: String, model: String? = nil, tlsKey: Data, answerKey: Data, sealingKey: Data) {
        self.id = id
        self.name = name
        self.model = model
        self.tlsKey = tlsKey
        self.answerKey = answerKey
        self.sealingKey = sealingKey
    }
}

// What the iPhone tells its Watch: the Macs that know it.
public struct WatchMacs: Hashable, Sendable, Codable {
    // Those of a Watch whose app was installed anew are for keys it no longer has.
    public var watchID: String
    public var macs: [PairedMac]

    public init(watchID: String, macs: [PairedMac]) {
        self.watchID = watchID
        self.macs = macs
    }
}

// A Watch as a Mac lists it.
public struct PairedWatch: Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}
