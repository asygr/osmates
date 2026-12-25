import NIOCore
import NIOEmbedded
import NIOWebSocket
import Testing

@testable import OSMatesRemote

@Suite struct WebSocketFrameCheckTests {
    let unmasked = WebSocketFrame(fin: true, opcode: .text, data: ByteBuffer(string: "{}"))
    let masked = WebSocketFrame(fin: true, opcode: .text, maskKey: .random(), data: ByteBuffer(string: "{}"))

    @Test func onlyMaskedFramesOfTheProtocolPass() throws {
        #expect(WebSocketFrameCheck.allows(masked) && !WebSocketFrameCheck.allows(unmasked))
        var reserved = masked
        reserved.rsv1 = true
        #expect(!WebSocketFrameCheck.allows(reserved))
        let opcode = try #require(WebSocketOpcode(encodedWebSocketOpcode: 0x3))
        #expect(
            !WebSocketFrameCheck.allows(
                WebSocketFrame(fin: true, opcode: opcode, maskKey: .random(), data: ByteBuffer())))
    }

    @Test func aBreachClosesWith1002() throws {
        let channel = EmbeddedChannel(handler: WebSocketFrameCheck())
        try channel.writeInbound(masked)
        #expect(try channel.readInbound(as: WebSocketFrame.self) == masked)
        try channel.writeInbound(unmasked)
        #expect(try channel.readInbound(as: WebSocketFrame.self) == nil)
        let close = try #require(try channel.readOutbound(as: WebSocketFrame.self))
        var data = close.unmaskedData
        #expect(close.opcode == .connectionClose && data.readInteger(as: UInt16.self) == 1002)
        #expect(!channel.isActive)
    }
}
