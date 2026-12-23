import NIOCore
import NIOEmbedded
import NIOHTTP1
import Testing

@testable import OSMatesRemote

// When a connection ends: with its device's removal and with the time its body has (docs/remote-protocol.md sections 3,
// 11).
@Suite struct RemoteConnectionHandlerTests {
    private let channel = EmbeddedChannel()

    init() throws {
        try channel.pipeline.syncOperations.addHandler(
            RemoteConnectionHandler(
                limits: RemoteConnectionHandler.Limits(), identify: { _ in true }, upgrades: { _, _ in false }))
        try channel.connect(to: SocketAddress(ipAddress: "127.0.0.1", port: 1)).wait()
    }

    private func ask() throws {
        try channel.writeInbound(HTTPServerRequestPart.head(.init(version: .http1_1, method: .DELETE, uri: "/")))
        try channel.writeInbound(HTTPServerRequestPart.end(nil))
    }

    private func answer() throws {
        try channel.writeOutbound(HTTPServerResponsePart.head(.init(version: .http1_1, status: .noContent)))
        try channel.writeOutbound(HTTPServerResponsePart.end(nil))
    }

    private func remove() throws {
        try channel.triggerUserOutboundEvent(RemoteConnectionHandler.CloseAfterAnswer()).wait()
    }

    @Test func aConnectionWithNothingOnItsWayClosesAtOnce() throws {
        try remove()
        #expect(!channel.isActive)
    }

    @Test func anAnswerWrittenJustBeforeIsNotCutOff() throws {
        try ask()
        try answer()
        try remove()
        #expect(channel.isActive)
        channel.embeddedEventLoop.advanceTime(by: .milliseconds(900))
        #expect(channel.isActive)
        channel.embeddedEventLoop.advanceTime(by: .milliseconds(100))
        #expect(!channel.isActive)
    }

    @Test func anAnswerReadLongAgoHoldsNothingUp() throws {
        try ask()
        try answer()
        channel.embeddedEventLoop.advanceTime(by: .seconds(2))
        try remove()
        #expect(!channel.isActive)
    }

    @Test func anAnswerUnderWayGoesOutFirst() throws {
        try ask()
        try remove()
        channel.embeddedEventLoop.advanceTime(by: .seconds(1))
        #expect(channel.isActive)
        try answer()
        #expect(try channel.readOutbound(as: HTTPServerResponsePart.self) != nil)
        channel.embeddedEventLoop.advanceTime(by: .seconds(1))
        #expect(!channel.isActive)
    }

    private func begin() throws {
        try channel.writeInbound(HTTPServerRequestPart.head(.init(version: .http1_1, method: .POST, uri: "/mcp")))
    }

    private func isLong() throws {
        try channel.triggerUserOutboundEvent(RemoteConnectionHandler.BodyIsLong(limit: .seconds(120))).wait()
    }

    @Test func aLongBodyHasItsOwnTimeAndNoMore() throws {
        try begin()
        channel.embeddedEventLoop.advanceTime(by: .seconds(5))
        try isLong()
        channel.embeddedEventLoop.advanceTime(by: .seconds(119))
        #expect(channel.isActive)
        channel.embeddedEventLoop.advanceTime(by: .seconds(1))
        #expect(!channel.isActive)
    }

    @Test func aBodyThatIsThereAlreadyHasNoTimeLeftToRunOut() throws {
        try begin()
        try channel.writeInbound(HTTPServerRequestPart.end(nil))
        try isLong()
        channel.embeddedEventLoop.advanceTime(by: .seconds(200))
        #expect(channel.isActive)
    }
}
