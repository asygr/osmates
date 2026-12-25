import NIOCore
import NIOWebSocket

// RFC 6455 5.1 to 5.3, before fragments are joined and drop these bits; a breach closes with 1002.
final class WebSocketFrameCheck: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = WebSocketFrame
    typealias InboundOut = WebSocketFrame
    typealias OutboundOut = WebSocketFrame

    static let protocolError: UInt16 = 1002

    private var failed = false

    static let opcodes: [WebSocketOpcode] = [.continuation, .text, .binary, .connectionClose, .ping, .pong]

    // A client's frames are masked.
    static func allows(_ frame: WebSocketFrame) -> Bool {
        frame.maskKey != nil && !frame.rsv1 && !frame.rsv2 && !frame.rsv3
            && opcodes.contains(frame.opcode)
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard !failed else { return }
        let frame = unwrapInboundIn(data)
        guard Self.allows(frame) else {
            failed = true
            var buffer = context.channel.allocator.buffer(capacity: 2)
            buffer.write(webSocketErrorCode: WebSocketErrorCode(codeNumber: Int(Self.protocolError)))
            let close = WebSocketFrame(fin: true, opcode: .connectionClose, data: buffer)
            let channel = context.channel
            context.writeAndFlush(wrapOutboundOut(close)).whenComplete { _ in channel.close(promise: nil) }
            return
        }
        context.fireChannelRead(data)
    }
}
