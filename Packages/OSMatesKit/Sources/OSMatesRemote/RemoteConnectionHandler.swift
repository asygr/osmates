import HTTPTypes
import NIOCore
import NIOHTTP1
import NIOHTTPTypes
import OSMatesRemoteProtocol

// One connection of the remote API: who it is once TLS is up, the time its first request has, a request that can't be
// read, and the end after a last answer.
final class RemoteConnectionHandler: ChannelDuplexHandler, RemovableChannelHandler {
    typealias InboundIn = HTTPRequestPart
    typealias InboundOut = HTTPRequestPart
    typealias OutboundIn = HTTPResponsePart
    typealias OutboundOut = HTTPResponsePart

    // An operation's word that it takes this request's body as a stream, which no time to the request's end bounds.
    struct BodyIsStream: Sendable {}

    // A device that was removed, or a key nothing admits anymore: the answer under way still goes out.
    struct CloseAfterAnswer: Sendable {}

    struct Limits: Sendable {
        // From the connection's start, so TLS is in it, to the request's end or its BodyIsStream.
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
    private var deadline: Scheduled<Void>?
    private var unanswered = 0
    private var isLast = false
    private var isLeaving = false
    private var hasSaidGoodbye = false

    init(limits: Limits, identify: @escaping @Sendable (any Channel) -> Bool) {
        self.limits = limits
        self.identify = identify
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
        guard !hasSaidGoodbye else { return }
        switch unwrapInboundIn(data) {
        case .head: unanswered += 1
        case .body: break
        case .end: if !isLeaving { deadline?.cancel() }
        }
        context.fireChannelRead(data)
    }

    func write(context: ChannelHandlerContext, data: NIOAny, promise: EventLoopPromise<Void>?) {
        guard !hasSaidGoodbye else {
            promise?.fail(ChannelError.ioOnClosedChannel)
            return
        }
        switch unwrapOutboundIn(data) {
        case .head(let head): isLast = head.headerFields[.connection]?.lowercased() == "close"
        case .body: break
        case .end:
            unanswered -= 1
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
        case is CloseAfterAnswer:
            guard !hasSaidGoodbye, !isLeaving else { break }
            guard unanswered > 0 else {
                context.close(promise: nil)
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
        context.write(wrapOutboundOut(.head(head)), promise: nil)
        context.write(wrapOutboundOut(.body(body)), promise: nil)
        context.writeAndFlush(wrapOutboundOut(.end(nil)), promise: nil)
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
