import CryptoKit
import Foundation
import NIOCore
import NIOSSH
import OSMatesMobileApplication
import OSMatesMobileDevice
import OSMatesMobileDomain
import OSMatesScreenViewer
import OSMatesScreenWire
import Synchronization

// Shells over SSH with this device's own key. The Mac between them carries bytes it can't read.
public struct SSHShells: ShellOpening {
    public struct Timing: Sendable {
        // For the whole way to a prompt.
        public var opening: Duration
        public var ping: Duration
        public var silence: Duration

        public init(opening: Duration = .seconds(20), ping: Duration = .seconds(10), silence: Duration = .seconds(30)) {
            (self.opening, self.ping, self.silence) = (opening, ping, silence)
        }
    }

    private let key: @Sendable () async throws(KeyFailure) -> TerminalKey
    private let timing: Timing

    public init(timing: Timing = Timing(), key: @escaping @Sendable () async throws(KeyFailure) -> TerminalKey) {
        self.key = key
        self.timing = timing
    }

    public init(keys: any DeviceKeys) {
        self.init { () throws(KeyFailure) in try await keys.terminalKey() }
    }

    public func publicKey() async throws(KeyFailure) -> String { try await key().publicLine }

    public func open(_ route: TerminalRoute, size: TerminalSize) async throws(ShellFailure) -> any Shell {
        let key: TerminalKey
        do throws(KeyFailure) {
            key = try await self.key()
        } catch {
            route.socket.close(.done)
            throw .keys(error)
        }
        let shell = SSHShell(socket: route.socket)
        do {
            try await shell.open(route, key: key, size: size, timing: timing)
        } catch {
            shell.close()
            throw shell.failure ?? .failed
        }
        return shell
    }
}

final class SSHShell: Shell {
    // What the machine printed and nobody read yet. Past it the machine waits.
    static let largestBacklog = 256 << 10

    private struct State {
        var failure: ShellFailure?
        var end: ShellEnd?
        var channel: (any Channel)?
        var bridge: (any Channel)?
        var unread = 0
        var isClosed = false
        var tasks: [Task<Void, Never>] = []
    }

    private let socket: any ScreenChannel
    private let printed: AsyncStream<Data>
    private let print: AsyncStream<Data>.Continuation
    private let state = Mutex(State())

    init(socket: any ScreenChannel) {
        self.socket = socket
        (printed, print) = AsyncStream.makeStream()
    }

    deinit { close() }

    // MARK: - Opening

    fileprivate func open(
        _ route: TerminalRoute, key: TerminalKey, size: TerminalSize, timing: SSHShells.Timing
    ) async throws {
        let admission = Admission(route: route, key: key) { [weak self] in self?.fail($0) }
        let bridge = try await ByteBridge { [weak self] channel in
            channel.eventLoop.makeCompletedFuture {
                let configuration = SSHClientConfiguration(userAuthDelegate: admission, serverAuthDelegate: admission)
                try channel.pipeline.syncOperations.addHandlers([
                    NIOSSHHandler(
                        role: .client(configuration), allocator: channel.allocator, inboundChildChannelInitializer: nil),
                    ErrorHandler { self?.fail(.failed) },
                ])
            }
        }
        state.withLock { $0.bridge = bridge.channel }
        let carrying = Task { [socket, weak self] in
            try? await bridge.run(
                receive: { [weak self] in
                    do {
                        return try await socket.receive()
                    } catch {
                        // Before the bridge closes, whose end says only that the connection is lost.
                        self?.note(ShellEnd((error as? ChannelEnd)?.code))
                        throw error
                    }
                }, send: { socket.send($0) })
            socket.close(.done)
        }
        let timer = Task { [weak self] in
            guard (try? await Task.sleep(for: timing.opening)) != nil else { return }
            self?.fail(.failed)
        }
        defer { timer.cancel() }
        keep(carrying)

        let loop = bridge.channel.eventLoop
        let ready = loop.makePromise(of: Void.self)
        let channel = try await loop.flatSubmit {
            let opened = loop.makePromise(of: (any Channel).self)
            bridge.channel.closeFuture.whenComplete { _ in
                opened.fail(ChannelError.eof)
                ready.fail(ChannelError.eof)
            }
            do {
                try bridge.channel.pipeline.syncOperations.handler(type: NIOSSHHandler.self)
                    .createChannel(opened) { [weak self] child, _ in
                        child.eventLoop.makeCompletedFuture {
                            guard let self else { throw ChannelError.eof }
                            try child.syncOptions?.setOption(ChannelOptions.autoRead, value: false)
                            try child.pipeline.syncOperations.addHandler(
                                ShellHandler(self, size: size, ready: ready))
                        }
                    }
            } catch {
                opened.fail(error)
            }
            return opened.futureResult
        }.get()
        state.withLock { $0.channel = channel }
        try await ready.futureResult.get()
        guard state.withLock({ $0.failure == nil && !$0.isClosed }) else { throw ChannelError.eof }
        keep(Task { [weak self, socket] in await Self.watch(socket, timing) { [weak self] in self?.end(.lost) } })
    }

    private func keep(_ task: Task<Void, Never>) {
        let isClosed = state.withLock { state in
            state.tasks.append(task)
            return state.isClosed
        }
        if isClosed { task.cancel() }
    }

    // The first reason counts: what follows from it says less.
    private func fail(_ failure: ShellFailure) {
        let bridge = state.withLock { state in
            if state.failure == nil { state.failure = state.end.map { .ended($0) } ?? failure }
            return state.bridge
        }
        bridge?.close(promise: nil)
    }

    var failure: ShellFailure? { state.withLock { $0.failure ?? $0.end.map { .ended($0) } } }

    // Each ping has the rest of the silence to be answered.
    private static func watch(
        _ socket: any ScreenChannel, _ timing: SSHShells.Timing, isSilent: @escaping @Sendable () -> Void
    ) async {
        while (try? await Task.sleep(for: timing.ping)) != nil {
            let limit = Task {
                guard (try? await Task.sleep(for: timing.silence - timing.ping)) != nil else { return }
                isSilent()
                socket.close(.silent)
            }
            let isThere = await socket.ping()
            limit.cancel()
            if !isThere { return }
        }
    }

    // MARK: - Its life

    func read() async throws(ShellEnd) -> Data {
        // The stream keeps its place: each read takes the next one.
        var iterator = printed.makeAsyncIterator()
        guard let data = await iterator.next() else {
            close()
            throw state.withLock { $0.end } ?? .lost
        }
        let channel = state.withLock { state in
            let wasFull = state.unread > Self.largestBacklog
            state.unread -= data.count
            return wasFull && state.unread <= Self.largestBacklog ? state.channel : nil
        }
        channel?.read()
        return data
    }

    func write(_ data: Data) {
        guard let channel = state.withLock({ $0.channel }) else { return }
        channel.writeAndFlush(
            SSHChannelData(type: .channel, data: .byteBuffer(channel.allocator.buffer(bytes: data))), promise: nil)
    }

    func resize(_ size: TerminalSize) {
        state.withLock { $0.channel }?.triggerUserOutboundEvent(
            SSHChannelRequestEvent.WindowChangeRequest(
                terminalCharacterWidth: size.columns, terminalRowHeight: size.rows, terminalPixelWidth: 0,
                terminalPixelHeight: 0), promise: nil)
    }

    func close() {
        let (tasks, bridge) = state.withLock { state in
            state.isClosed = true
            defer { state.tasks = [] }
            return (state.tasks, state.bridge)
        }
        print.finish()
        for task in tasks { task.cancel() }
        bridge?.close(promise: nil)
        socket.close(.done)
    }

    fileprivate func took(_ data: Data) {
        state.withLock { $0.unread += data.count }
        print.yield(data)
    }

    // Why the shell is about to end. What the machine printed before is still on its way.
    private func note(_ end: ShellEnd?) {
        state.withLock { $0.end = $0.end ?? end }
    }

    fileprivate func end(_ end: ShellEnd) {
        note(end)
        print.finish()
    }

    fileprivate var hasRoom: Bool { state.withLock { $0.unread <= Self.largestBacklog } }
}

extension ShellEnd {
    // Nil where the shell's own end can say more.
    fileprivate init?(_ code: ScreenClose?) {
        switch code {
        case .machineStopped: self = .machineStopped
        case .deviceRemoved: self = .deviceRemoved
        default: return nil
        }
    }
}

// Asks for a terminal and a shell in it, then carries their bytes.
private final class ShellHandler: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData

    // Weak: the shell's owner lets go of it, and its channel goes with it.
    private weak var shell: SSHShell?
    private let size: TerminalSize
    private let ready: EventLoopPromise<Void>
    private var answers = 0
    private var status: Int?
    // The machine closed the shell, not the connection under it.
    private var hasEnded = false

    init(_ shell: SSHShell, size: TerminalSize, ready: EventLoopPromise<Void>) {
        (self.shell, self.size, self.ready) = (shell, size, ready)
    }

    func channelActive(context: ChannelHandlerContext) {
        context.triggerUserOutboundEvent(
            SSHChannelRequestEvent.PseudoTerminalRequest(
                wantReply: true, term: "xterm-256color", terminalCharacterWidth: size.columns,
                terminalRowHeight: size.rows, terminalPixelWidth: 0, terminalPixelHeight: 0,
                terminalModes: SSHTerminalModes([:])), promise: nil)
        context.triggerUserOutboundEvent(SSHChannelRequestEvent.ShellRequest(wantReply: true), promise: nil)
        context.fireChannelActive()
        context.read()
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard case .byteBuffer(let buffer) = unwrapInboundIn(data).data else { return }
        shell?.took(Data(buffer.readableBytesView))
    }

    func channelReadComplete(context: ChannelHandlerContext) {
        if shell?.hasRoom == true { context.read() }
        context.fireChannelReadComplete()
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        switch event {
        case is ChannelSuccessEvent:
            answers += 1
            if answers == 2 { ready.succeed() }
        case is ChannelFailureEvent:
            ready.fail(ChannelError.operationUnsupported)
            context.close(promise: nil)
        case let event as SSHChannelRequestEvent.ExitStatus:
            status = event.exitStatus
            hasEnded = true
        case is SSHChannelRequestEvent.ExitSignal: hasEnded = true
        case ChannelEvent.inputClosed: hasEnded = true
        default: context.fireUserInboundEventTriggered(event)
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        ready.fail(ChannelError.eof)
        shell?.end(hasEnded ? .exited(status) : .lost)
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        context.close(promise: nil)
    }
}

private final class ErrorHandler: ChannelInboundHandler {
    typealias InboundIn = Any

    private let failed: () -> Void

    init(_ failed: @escaping () -> Void) { self.failed = failed }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        failed()
        context.close(promise: nil)
    }
}

// Who this device is to the machine, and which machine it takes for the right one.
private final class Admission: NIOSSHClientUserAuthenticationDelegate, NIOSSHClientServerAuthenticationDelegate,
    Sendable
{
    private struct Refused: Error {}

    private let userName: String
    private let hostKeys: Set<NIOSSHPublicKey>
    private let key: NIOSSHPrivateKey
    private let hasOffered = Mutex(false)
    private let failed: @Sendable (ShellFailure) -> Void

    init(route: TerminalRoute, key: TerminalKey, failed: @escaping @Sendable (ShellFailure) -> Void) {
        userName = route.userName
        // The Mac names every key of the machine, also of kinds this library doesn't speak.
        hostKeys = Set(route.hostKeys.compactMap { try? NIOSSHPublicKey(openSSHPublicKey: $0) })
        self.key =
            switch key {
            case .enclave(let key): NIOSSHPrivateKey(secureEnclaveP256Key: key)
            case .memory(let key): NIOSSHPrivateKey(p256Key: key)
            }
        self.failed = failed
    }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        guard hostKeys.contains(hostKey) else {
            failed(.otherHost)
            return validationCompletePromise.fail(Refused())
        }
        validationCompletePromise.succeed()
    }

    // Asked again, the machine refused the key.
    func nextAuthenticationType(
        availableMethods: NIOSSHAvailableUserAuthenticationMethods,
        nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>
    ) {
        let isFirst = hasOffered.withLock { hasOffered in
            defer { hasOffered = true }
            return !hasOffered
        }
        guard isFirst, availableMethods.contains(.publicKey) else {
            failed(.notAdmitted)
            return nextChallengePromise.fail(Refused())
        }
        nextChallengePromise.succeed(
            NIOSSHUserAuthenticationOffer(
                username: userName, serviceName: "", offer: .privateKey(.init(privateKey: key))))
    }
}
