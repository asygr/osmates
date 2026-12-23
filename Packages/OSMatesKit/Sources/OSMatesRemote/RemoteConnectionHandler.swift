import HTTPTypes
import NIOCore
import NIOHTTP1
import NIOHTTPTypesHTTP1
import OSMatesRemoteProtocol

// One connection of the remote API: who it is once TLS is up, the time its first request has, a request that can't be
// read, and the end after a last answer.
final class RemoteConnectionHandler: ChannelDuplexHandler, RemovableChannelHandler {
    typealias InboundIn = HTTPServerRequestPart
    typealias InboundOut = HTTPServerRequestPart
    typealias OutboundIn = HTTPServerResponsePart
    typealias OutboundOut = HTTPServerResponsePart

    // An operation's word that it takes this request's body as a stream, which no time to the request's end bounds.
    struct BodyIsStream: Sendable {}

    // An operation's word that this request's body is long, and has this much time from now.
    struct BodyIsLong: Sendable {
        var limit: Duration
    }

    // A device that was removed, or a key nothing admits anymore: the answer under way still goes out.
    struct CloseAfterAnswer: Sendable {}

    struct Limits: Sendable {
        // From the connection's start, so TLS is in it, to the request's end or its BodyIsStream or BodyIsLong.
        var firstRequest = Duration.seconds(10)
        // What the client still sends after a last answer is dropped this long: closing at once can reset the
        // connection before it read the answer (RFC 9112 9.6).
        var goodbye = Duration.seconds(1)
        // An answer that is a stream has no end of its own.
        var lastAnswer = Duration.seconds(2)
    }

    private struct Unreadable: Error {}

    private let limits: Limits
    private let identify: @Sendable (any Channel) -> Bool
    private let upgrades: (any Channel, HTTPRequestHead) -> Bool
    private var deadline: Scheduled<Void>?
    private var isFirst = true
    private var isReading = false
    private var unanswered = 0
    private var answeredAt: NIODeadline?
    private var hasRefusedUpgrade = false
    private var isLast = false
    private var isLeaving = false
    private var hasSaidGoodbye = false
    // A WebSocket's from its answer on, which is a head alone: what passes then is no HTTP.
    private var hasSwitched = false

    // `upgrades`: whether the connection's first request becomes what it asks for in place of an answer.
    init(
        limits: Limits, identify: @escaping @Sendable (any Channel) -> Bool,
        upgrades: @escaping (any Channel, HTTPRequestHead) -> Bool
    ) {
        (self.limits, self.identify, self.upgrades) = (limits, identify, upgrades)
    }

    func handlerAdded(context: ChannelHandlerContext) {
        deadline = close(context.channel, in: limits.firstRequest)
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        deadline?.cancel()
    }

    func channelActive(context: ChannelHandlerContext) {
        guard identify(context.channel) else {
            context.close(promise: nil)
            return
        }
        context.fireChannelActive()
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard !hasSwitched else { return context.fireChannelRead(data) }
        guard !hasSaidGoodbye else { return }
        switch unwrapInboundIn(data) {
        case .head(let head):
            unanswered += 1
            isReading = true
            defer { isFirst = false }
            if head.headers.contains(name: "upgrade"), !(isFirst && upgrades(context.channel, head)) {
                hasRefusedUpgrade = true
                return context.fireChannelRead(wrapInboundOut(.head(Self.plain(head))))
            }
        case .body: break
        case .end:
            isReading = false
            if !isLeaving { deadline?.cancel() }
        }
        context.fireChannelRead(data)
    }

    func write(context: ChannelHandlerContext, data: NIOAny, promise: EventLoopPromise<Void>?) {
        guard !hasSwitched else { return context.write(data, promise: promise) }
        guard !hasSaidGoodbye else {
            promise?.fail(ChannelError.ioOnClosedChannel)
            return
        }
        switch unwrapOutboundIn(data) {
        case .head(var head):
            if hasRefusedUpgrade { head.headers.replaceOrAdd(name: "connection", value: "close") }
            isLast = head.headers["connection"].contains { $0.lowercased() == "close" }
            hasSwitched = head.status == .switchingProtocols
            return context.write(wrapOutboundOut(.head(head)), promise: promise)
        case .body: break
        case .end:
            unanswered -= 1
            answeredAt = context.eventLoop.now
            if isLast || isLeaving && unanswered == 0 { sayGoodbye(context.channel) }
        }
        context.write(data, promise: promise)
    }

    func triggerUserOutboundEvent(
        context: ChannelHandlerContext, event: Any, promise: EventLoopPromise<Void>?
    ) {
        switch event {
        case is BodyIsStream:
            if !hasSaidGoodbye, !isLeaving { deadline?.cancel() }
        case let body as BodyIsLong:
            guard isReading, !hasSaidGoodbye, !isLeaving else { break }
            deadline?.cancel()
            deadline = close(context.channel, in: body.limit)
        case is CloseAfterAnswer:
            guard !hasSaidGoodbye, !isLeaving else { break }
            guard unanswered > 0 else {
                closeOnceRead(context)
                break
            }
            isLeaving = true
            deadline?.cancel()
            deadline = close(context.channel, in: limits.lastAnswer)
        default:
            context.triggerUserOutboundEvent(event, promise: promise)
            return
        }
        promise?.succeed()
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        guard !hasSaidGoodbye else { return }
        guard let unreadable = error as? HTTPParserError else {
            context.fireErrorCaught(error)
            return
        }
        // In the middle of a body, whose reader has to fail rather than take what came for the whole.
        guard unanswered == 0 else {
            context.fireErrorCaught(Unreadable())
            context.close(promise: nil)
            return
        }
        let problem =
            if case .headerOverflow = unreadable {
                ProblemError(431, .tooLarge, "The request's header is more than the Mac takes.")
            } else {
                ProblemError(400, .invalidRequest, "The request can't be read.")
            }
        guard let (head, body) = try? RemoteAnswer.encoded(problem, isLast: true) else {
            context.close(promise: nil)
            return
        }
        sayGoodbye(context.channel)
        context.write(wrapOutboundOut(.head(HTTPResponseHead(head))), promise: nil)
        context.write(wrapOutboundOut(.body(.byteBuffer(body))), promise: nil)
        context.writeAndFlush(wrapOutboundOut(.end(nil)), promise: nil)
    }

    // NIO's upgrade handler loses the request it can't upgrade, so it sees none. NIO's decoder reads nothing after such
    // a request, so its answer is the connection's last.
    private static func plain(_ head: HTTPRequestHead) -> HTTPRequestHead {
        var head = head
        head.headers.remove(name: "upgrade")
        head.headers.replaceOrAdd(name: "connection", value: "close")
        return head
    }

    // The answer written last may still be on its way.
    private func closeOnceRead(_ context: ChannelHandlerContext) {
        let now = context.eventLoop.now
        guard let end = answeredAt.map({ $0 + RemoteHTTPServer.timeAmount(limits.goodbye) }), end > now else {
            return context.close(promise: nil)
        }
        hasSaidGoodbye = true
        deadline?.cancel()
        let channel = context.channel
        deadline = context.eventLoop.scheduleTask(deadline: end) { channel.close(promise: nil) }
    }

    private func sayGoodbye(_ channel: any Channel) {
        hasSaidGoodbye = true
        deadline?.cancel()
        deadline = close(channel, in: limits.goodbye)
    }

    private func close(_ channel: any Channel, in time: Duration) -> Scheduled<Void> {
        channel.eventLoop.scheduleTask(in: RemoteHTTPServer.timeAmount(time)) { channel.close(promise: nil) }
    }
}
