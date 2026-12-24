import Foundation
import OSMatesApplication
import OSMatesMobileClient
import OSMatesMobileDevice
import OSMatesMobileDomain
import OSMatesScreenViewer
import OSMatesScreenWire
import Synchronization

// What the two ends of a screen's socket between the app and osmates-remoted say: a screen's own messages as they are,
// and what only the WebSocket knows. A byte of type, the length of what follows in 4 bytes, and that, as `ViewChannel`
// reads it.
enum ScreenRelayMessage: Hashable, Sendable {
    case message(Data)
    case ping(UInt32)
    case pong(UInt32)
    // Nil when the connection broke without a code.
    case end(UInt16?)

    static let headerSize = 5

    var encoded: Data {
        switch self {
        case .message(let data): Self.frame(0x51, data)
        case .ping(let number): Self.frame(0x52, Self.bytes(number))
        case .pong(let number): Self.frame(0x53, Self.bytes(number))
        case .end(let code): Self.frame(0x54, Self.bytes(code ?? 0))
        }
    }

    init?(_ data: Data) {
        guard data.count >= Self.headerSize, let type = data.first else { return nil }
        let rest = Data(data.dropFirst(Self.headerSize))
        switch type {
        case 0x51: self = .message(rest)
        case 0x52 where rest.count == 4: self = .ping(Self.number(rest))
        case 0x53 where rest.count == 4: self = .pong(Self.number(rest))
        case 0x54 where rest.count == 2:
            let code: UInt16 = Self.number(rest)
            self = .end(code == 0 ? nil : code)
        default: return nil
        }
    }

    private static func frame(_ type: UInt8, _ rest: Data) -> Data {
        var out = Data(capacity: headerSize + rest.count)
        out.append(type)
        out.append(bytes(UInt32(rest.count)))
        out.append(rest)
        return out
    }

    private static func bytes(_ number: some FixedWidthInteger) -> Data {
        withUnsafeBytes(of: number.bigEndian) { Data($0) }
    }

    private static func number<Number: FixedWidthInteger>(_ bytes: Data) -> Number {
        bytes.reduce(0) { $0 << 8 | Number($1) }
    }
}

extension MacRelay {
    // Returns once either end went. The ticket in the path is this Mac's key's, not one connection's.
    public func serveScreen(
        _ mac: OSMatesMobileDomain.PairedMac, at path: String, over app: any ViewChannel
    ) async {
        defer { app.close() }
        guard let reached = try? await ReachedMac.reach(mac, with: identity, agent: agent) else { return }
        defer { reached.close() }
        guard let screen = try? await reached.socket(path) else { return }
        await carry(screen, over: app)
    }

    func carry(_ screen: any ScreenChannel, over app: any ViewChannel) async {
        let writer = BoundedWriter(channel: app, bound: 2 * ScreenWire.largestToViewer)
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                while true {
                    do throws(ChannelEnd) {
                        let message = try await screen.receive()
                        guard writer.put(ScreenRelayMessage.message(message).encoded) else { return }
                        // The other Mac sends no faster than the app reads.
                        await writer.waits(for: 0)
                    } catch {
                        _ = writer.put(ScreenRelayMessage.end(error.code?.rawValue).encoded)
                        return await writer.waits(for: 0)
                    }
                }
            }
            group.addTask {
                for await data in app.messages {
                    switch ScreenRelayMessage(data) {
                    case .message(let message): screen.send(message)
                    case .ping(let number):
                        // Beside the messages, which don't wait for the network here.
                        Task {
                            guard await screen.ping() else { return }
                            _ = writer.put(ScreenRelayMessage.pong(number).encoded)
                        }
                    case .end(let code): return screen.close(code.flatMap(ScreenClose.init) ?? .done)
                    case .pong, nil: return screen.close(.malformed)
                    }
                }
                screen.close(.goingAway)
            }
            await group.next()
            screen.close(.goingAway)
            app.close()
            group.cancelAll()
        }
    }
}

// The app's end of it.
final class RelayedScreen: ScreenChannel {
    // A second of input, or a clipboard. More means that osmates-remoted hangs.
    static let largestBacklog = ScreenWire.largestToHost + (1 << 20)

    private struct State {
        var next: UInt32 = 1
        var pings: [UInt32: CheckedContinuation<Bool, Never>] = [:]
        var hasEnded = false
    }

    private let socket: any ViewChannel
    private let writer: BoundedWriter
    private let state = Mutex(State())
    private let reading: Reading

    init(_ socket: any ViewChannel) {
        self.socket = socket
        writer = BoundedWriter(channel: socket, bound: Self.largestBacklog)
        reading = Reading(socket)
    }

    // For `receive`'s one caller.
    private final class Reading: @unchecked Sendable {
        var iterator: AsyncStream<Data>.AsyncIterator

        init(_ socket: any ViewChannel) { iterator = socket.messages.makeAsyncIterator() }

        func next() async -> Data? { await iterator.next() }
    }

    deinit { socket.close() }

    func receive() async throws(ChannelEnd) -> Data {
        while let data = await reading.next() {
            switch ScreenRelayMessage(data) {
            case .message(let message): return message
            case .pong(let number): answered(number)
            case .end(let code):
                finish()
                throw ChannelEnd(code.flatMap(ScreenClose.init))
            case .ping, nil:
                finish()
                throw ChannelEnd(.malformed)
            }
        }
        finish()
        throw ChannelEnd()
    }

    func send(_ message: Data) {
        if !writer.put(ScreenRelayMessage.message(message).encoded) { socket.close() }
    }

    func ping() async -> Bool {
        await withCheckedContinuation { continuation in
            let number: UInt32? = state.withLock { state in
                guard !state.hasEnded else { return nil }
                defer { state.next &+= 1 }
                state.pings[state.next] = continuation
                return state.next
            }
            guard let number else { return continuation.resume(returning: false) }
            if !writer.put(ScreenRelayMessage.ping(number).encoded) { finish() }
        }
    }

    private func answered(_ number: UInt32) {
        state.withLock { $0.pings.removeValue(forKey: number) }?.resume(returning: true)
    }

    private func finish() {
        let left = state.withLock { state in
            state.hasEnded = true
            defer { state.pings = [:] }
            return state.pings.values.map(\.self)
        }
        for ping in left { ping.resume(returning: false) }
    }

    func close(_ code: ScreenClose) {
        _ = writer.put(ScreenRelayMessage.end(code.rawValue).encoded)
        finish()
        socket.close()
    }
}
