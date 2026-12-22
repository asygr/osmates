import Foundation

// The text frames of a device connection, either end: what the routes read and write, without NIO (ADR-0151).
public protocol DeviceChannel: Sendable {
    // Ends when the connection closes.
    var frames: AsyncStream<Data> { get }
    func send(_ frame: Data) async
    // The other end's close is waited for `waiting`.
    func close(_ close: DeviceClose, waiting: Duration) async
    // Closes it now as going away (1001): the other end keeps what the connection carried, as for a cut.
    func leave() async
    // Once `frames` ended: the other end closed it as done, rather than the connection being cut or refused.
    var endedNormally: Bool { get }
    // A view's message, as one binary frame, which goes without waiting for the frames before it (ADR-0174).
    func send(binary frame: Data) async
    // Returns once what waits to be written is under the connection's high water mark.
    func waitUntilWritable() async
    // A text frame, after which the close an unpairing makes sends `last` first, as a view's opening and its
    // `ended(notAllowed)` (ADR-0174).
    func send(_ frame: Data, thenOnUnpairing last: Data) async
}

extension DeviceChannel {
    public func close(_ close: DeviceClose) async {
        await self.close(close, waiting: .seconds(5))
    }
}

// How a connection closes: an RFC 6455 code, or one from 4000 on that its protocol gives a meaning, and words.
public struct DeviceClose: Hashable, Sendable {
    public var code: UInt16
    public var reason: String?

    public init(code: UInt16, reason: String? = nil) {
        self.code = code
        self.reason = reason
    }

    public static let normal = DeviceClose(code: 1000)
    public static let goingAway = DeviceClose(code: 1001)
    public static let protocolError = DeviceClose(code: 1002)
}
