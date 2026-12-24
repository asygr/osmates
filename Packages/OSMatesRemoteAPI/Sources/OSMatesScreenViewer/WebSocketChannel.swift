import Foundation
import OSMatesScreenWire
import Synchronization

public final class WebSocketChannel: ScreenChannel {
    private let task: URLSessionWebSocketTask

    // The session holds the keys of both ends, and ends the socket when it is invalidated.
    public init(session: URLSession, url: URL, subprotocol: String = ScreenWire.subprotocol) {
        var request = URLRequest(url: url)
        request.networkServiceType = .responsiveData
        request.setValue(subprotocol, forHTTPHeaderField: "Sec-WebSocket-Protocol")
        task = session.webSocketTask(with: request)
        // The default is 1 MiB, which a large key frame passes.
        task.maximumMessageSize = ScreenWire.largestToViewer
        task.resume()
    }

    deinit { task.cancel(with: .goingAway, reason: nil) }

    public func receive() async throws(ChannelEnd) -> Data {
        do {
            if case .data(let data) = try await task.receive() { return data }
            close(.malformed)
            throw ChannelEnd(.malformed)
        } catch let end as ChannelEnd {
            throw end
        } catch {
            throw ChannelEnd(ScreenClose(rawValue: UInt16(clamping: task.closeCode.rawValue)))
        }
    }

    // An error also ends receive(), which says it once for both.
    public func send(_ message: Data) { task.send(.data(message)) { _ in } }

    public func ping() async -> Bool {
        await withCheckedContinuation { continuation in
            // Nothing says that URLSession calls the handler once, and a second resume would end the app.
            let waiting = Mutex<CheckedContinuation<Bool, Never>?>(continuation)
            task.sendPing { error in
                let first = waiting.withLock { waiting in
                    defer { waiting = nil }
                    return waiting
                }
                first?.resume(returning: error == nil)
            }
        }
    }

    public func close(_ code: ScreenClose) {
        task.cancel(
            with: URLSessionWebSocketTask.CloseCode(rawValue: Int(code.rawValue)) ?? .normalClosure, reason: nil)
    }
}
