import Foundation
import OSMatesScreenWire

// What carries one view's messages both ways: a WebSocket to a Mac, or the fake Mac in this process.
public protocol ScreenChannel: Sendable {
    // The next message, for one reader. Throws once nothing more comes.
    func receive() async throws(ChannelEnd) -> Data
    // In the order of the calls. Nothing waits for the network here.
    func send(_ message: Data)
    // False when no answer came because the channel ended.
    func ping() async -> Bool
    func close(_ code: ScreenClose)
}

public struct ChannelEnd: Error, Hashable, Sendable {
    // Nil when the connection broke without one.
    public var code: ScreenClose?

    public init(_ code: ScreenClose? = nil) { self.code = code }
}
