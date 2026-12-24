import Foundation
import Network
import OSMatesDomain
import OSMatesScreenWire
import Synchronization

@testable import OSMatesRemote

// A viewer's end of a screen's WebSocket, on Network.framework as an iPhone has it.
final class ScreenSocketClient: Sendable {
    struct Received: Sendable {
        var data: Data
        var at: Double
    }

    private let connection: NWConnection
    private let state = Mutex((received: [Received](), close: UInt16?.none, isReady: false, hasEnded: false))
    private let take: (@Sendable (Data, _ at: Double) -> Void)?

    // `take` gets each message in place of `received`.
    init(
        _ port: Int, _ path: String, as identity: DeviceIdentity, answersPings: Bool = true,
        subprotocol: String = ScreenWire.subprotocol, take: (@Sendable (Data, _ at: Double) -> Void)? = nil
    ) {
        self.take = take
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters = NWParameters(tls: DeviceTLS.client(identity, pin: nil) { _ in }, tcp: tcp)
        let socket = NWProtocolWebSocket.Options()
        socket.autoReplyPing = answersPings
        socket.maximumMessageSize = ScreenWire.largestToViewer
        socket.setSubprotocols([subprotocol])
        parameters.defaultProtocolStack.applicationProtocols.insert(socket, at: 0)
        guard let url = URL(string: "wss://127.0.0.1:\(port)\(path)") else { preconditionFailure("no path: \(path)") }
        connection = NWConnection(to: .url(url), using: parameters)
        connection.stateUpdateHandler = { [weak self] new in
            switch new {
            case .ready: self?.state.withLock { $0.isReady = true }
            case .failed, .waiting, .cancelled: self?.state.withLock { $0.hasEnded = true }
            default: break
            }
        }
        connection.start(queue: DispatchQueue(label: "screen-viewer", qos: .userInteractive))
        read()
    }

    deinit { connection.cancel() }

    var isReady: Bool { state.withLock { $0.isReady } }
    var hasEnded: Bool { state.withLock { $0.hasEnded } }
    var received: [Data] { state.withLock { $0.received.map(\.data) } }
    var close: ScreenClose? { state.withLock { $0.close.flatMap(ScreenClose.init) } }
    var closeCode: UInt16? { state.withLock { $0.close } }

    private func read() {
        connection.receiveMessage { [weak self] data, context, _, error in
            guard let self else { return }
            let now = ScreenClock.seconds
            let metadata =
                context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
            if metadata?.opcode == .close, let code = metadata.map({ Self.number(of: $0.closeCode) }) {
                state.withLock { $0.close = code }
            } else if metadata?.opcode == .binary, let data {
                if let take {
                    take(data, now)
                } else {
                    state.withLock { $0.received.append(Received(data: data, at: now)) }
                }
            }
            guard error == nil, metadata != nil, metadata?.opcode != .close else {
                state.withLock { $0.hasEnded = true }
                return
            }
            read()
        }
    }

    private static func number(of code: NWProtocolWebSocket.CloseCode) -> UInt16 {
        switch code {
        case .protocolCode(let defined): defined.rawValue
        case .applicationCode(let number), .privateCode(let number): number
        @unknown default: 0
        }
    }

    func send(_ data: Data, _ opcode: NWProtocolWebSocket.Opcode = .binary) {
        let context = NWConnection.ContentContext(
            identifier: "message", metadata: [NWProtocolWebSocket.Metadata(opcode: opcode)])
        connection.send(
            content: data, contentContext: context, isComplete: true, completion: .contentProcessed { _ in })
    }

    func send(_ message: ViewerMessage) throws { send(try message.encoded()) }

    func cancel() { connection.cancel() }
}
