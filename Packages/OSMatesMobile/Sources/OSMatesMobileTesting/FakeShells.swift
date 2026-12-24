import Foundation
import OSMatesMobileApplication
import OSMatesMobileDomain
import OSMatesScreenViewer
import OSMatesScreenWire
import Synchronization

// A socket nobody answers on.
public struct NoChannel: ScreenChannel {
    public init() {}

    public func receive() async throws(ChannelEnd) -> Data { throw ChannelEnd() }
    public func send(_ message: Data) {}
    public func ping() async -> Bool { false }
    public func close(_ code: ScreenClose) {}
}

// Shells the test plays the machine of.
public final class FakeShells: ShellOpening {
    private let state = Mutex((failures: [ShellFailure](), opened: [FakeShellSession]()))

    public init() {}

    public func refuse(_ failures: ShellFailure...) { state.withLock { $0.failures += failures } }
    public var opened: [FakeShellSession] { state.withLock { $0.opened } }

    public func publicKey() async throws(KeyFailure) -> String { "ecdsa-sha2-nistp256 KEY" }

    public func open(_ route: TerminalRoute, size: TerminalSize) async throws(ShellFailure) -> any Shell {
        let answer = state.withLock { state -> Result<FakeShellSession, ShellFailure> in
            guard state.failures.isEmpty else { return .failure(state.failures.removeFirst()) }
            let shell = FakeShellSession(size: size)
            state.opened.append(shell)
            return .success(shell)
        }
        return try answer.get()
    }
}

public final class FakeShellSession: Shell {
    private let state: Mutex<(sizes: [TerminalSize], written: Data, isClosed: Bool, end: ShellEnd)>
    private let output: AsyncStream<Data>
    private let print: AsyncStream<Data>.Continuation

    init(size: TerminalSize) {
        state = Mutex(([size], Data(), false, .lost))
        (output, print) = AsyncStream.makeStream()
    }

    public var sizes: [TerminalSize] { state.withLock { $0.sizes } }
    public var written: Data { state.withLock { $0.written } }
    public var isClosed: Bool { state.withLock { $0.isClosed } }

    public func print(_ text: String) { print.yield(Data(text.utf8)) }
    public func end(_ end: ShellEnd) {
        state.withLock { $0.end = end }
        print.finish()
    }

    public func read() async throws(ShellEnd) -> Data {
        var iterator = output.makeAsyncIterator()
        guard let data = await iterator.next() else { throw state.withLock { $0.end } }
        return data
    }

    public func write(_ data: Data) { state.withLock { $0.written += data } }
    public func resize(_ size: TerminalSize) { state.withLock { $0.sizes.append(size) } }
    public func close() {
        state.withLock { $0.isClosed = true }
        print.finish()
    }
}
