import Foundation
import OSMatesDomain

// A running machine's picture, which its views share. Its pixels are Core Video's, so only the process that makes it and
// the screens that read it know more of it (ADR-0174 point 3).
public protocol ViewSource: Sendable {}

// The guest's capture connection as a Virtualization.framework machine's source reads it, once `capture/open`
// switched it: its events within their bounds, and the credits and full requests that pace it (ADR-0174 point 4).
public protocol CaptureChannel: AnyObject, Sendable {
    // Ends with the connection; throws for what broke its protocol.
    var events: AsyncThrowingStream<CaptureEvent, any Error> { get }
    // The credits out now, at most `CaptureLimits.maximumCredits`.
    var credits: Int { get }
    func give(_ credits: Int) throws
    // Everything at the next credit, under a new token, which the full frame's end carries back.
    @discardableResult
    func askFull() -> UInt64
    func close()
}

// Why no capture connection opened.
public enum CaptureOpenFailure: Error, Hashable, Sendable {
    // An agent without `capture/open`, which updates itself to this build.
    case agentTooOld
}

// A view's socket in the worker: whole messages from the viewer, and writes that never wait (ADR-0174 point 12).
public protocol ViewChannel: AnyObject, Sendable {
    // Each message the viewer wrote, its header included. Ends at the socket's close or error, or at a length past
    // the view's cap, and reads no more while what waits for the reader passes its bound.
    var messages: AsyncStream<Data> { get }
    // What the socket takes now without waiting; nil once the other end went.
    func write(_ bytes: Data) -> Int?
    // Calls `handler` once, when the socket can take more.
    func whenWritable(_ handler: @escaping @Sendable () -> Void)
    // True once this end or the other closed the socket, asked of the system: it says so while messages the other end
    // wrote before still wait here.
    var isClosed: Bool { get }
    func close()
}

// osmatesd's side of a device's view: the checks, the count and the trail (ADR-0174 point 1).
public protocol RemoteViewHosting: Sendable {
    // The worker's end of the view's socket; refused with `remoteViewUnavailable` for a machine that doesn't run, has
    // no display or already has 2 views.
    func openRemoteView(of machine: String, for device: DeviceReference) async throws
        -> (opened: RemoteViewOpened, socket: FileHandle)
    // Only views the worker opened; once the sequence is past `after`, waiting up to `wait`.
    func viewers(after sequence: UInt64?, waiting wait: Duration) async throws -> RemoteViewers
}
