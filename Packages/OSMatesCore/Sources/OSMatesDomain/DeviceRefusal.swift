import Foundation

// Why a Mac refused the other: a ServiceError's code, its words, and the device protocol's version it speaks.
public struct DeviceRefusal: Codable, Hashable, Sendable {
    public var code: String
    public var message: String
    public var version: Int?
    // A view refused for this reason, with the machine's name as the message, so the viewing Mac words it (ADR-0174).
    public var viewReason: RemoteViewReason?

    public init(code: String, message: String, version: Int? = nil, viewReason: RemoteViewReason? = nil) {
        self.code = code
        self.message = message
        self.version = version
        self.viewReason = viewReason
    }

    var isWithinBounds: Bool {
        code.utf8.count <= 64 && message.utf8.count <= 2048 && version.map { (1...1000).contains($0) } ?? true
    }
}
