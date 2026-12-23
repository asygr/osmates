import NIOCore
import NIOWebSocket

// RFC 6455 5.1 to 5.3, before fragments are joined and drop these bits; a breach closes with 1002.
final class WebSocketFrameCheck: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = WebSocketFrame
    typealias InboundOut = WebSocketFrame
    typealias OutboundOut = WebSocketFrame

    // The server reads a client's frames, which are masked.
    private let readsMasked: Bool
    private var failed = false

    init(readsMasked: Bool) {
        self.readsMasked = readsMasked
    }

    static let opcodes: [WebSocketOpcode] = [.continuation, .text, .binary, .connectionClose, .ping, .pong]

    static func allows(_ frame: WebSocketFrame, masked: Bool) -> Bool {
        (frame.maskKey != nil) == masked && !frame.rsv1 && !frame.rsv2 && !frame.rsv3
            && opcodes.contains(frame.opcode)
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard !failed else { return }
        let frame = unwrapInboundIn(data)
        guard Self.allows(frame, masked: readsMasked) else {
            failed = true
            var buffer = context.channel.allocator.buffer(capacity: 2)
            buffer.write(webSocketErrorCode: WebSocketErrorCode(codeNumber: Int(DeviceClose.protocolError.code)))
            let close = WebSocketFrame(
                fin: true, opcode: .connectionClose, maskKey: readsMasked ? nil : .random(), data: buffer)
            let channel = context.channel
            context.writeAndFlush(wrapOutboundOut(close)).whenComplete { _ in channel.close(promise: nil) }
            return
        }
        context.fireChannelRead(data)
    }
}
