import Foundation
import NIOCore
import NIOPosix

// A pair of connected sockets in this process: an SSH library wants a channel of its own, and the bytes come and go
// through another program's WebSocket. Either side is read only as fast as the other takes it.
public struct ByteBridge: Sendable {
    // Where SSH runs.
    public let channel: any Channel
    private let far: NIOAsyncChannel<ByteBuffer, ByteBuffer>

    public init(_ initialize: @escaping @Sendable (any Channel) -> EventLoopFuture<Void>) async throws {
        var ends: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &ends) == 0 else {
            throw IOError(errnoCode: errno, reason: "socketpair")
        }
        let bootstrap = ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton)
        do {
            far = try await bootstrap.withConnectedSocket(ends[1]) { channel in
                channel.eventLoop.makeCompletedFuture {
                    try NIOAsyncChannel<ByteBuffer, ByteBuffer>(wrappingChannelSynchronously: channel)
                }
            }
        } catch {
            for end in ends { Darwin.close(end) }
            throw error
        }
        do {
            channel = try await ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton)
                .channelInitializer(initialize)
                .withConnectedSocket(ends[0]).get()
        } catch {
            try? await far.channel.close()
            throw error
        }
    }

    // Until either side ends, or `receive` throws.
    public func run(
        receive: @escaping @Sendable () async throws -> Data?, send: @escaping @Sendable (Data) -> Void
    ) async throws {
        try await far.executeThenClose { inbound, outbound in
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    while let data = try await receive() { try await outbound.write(ByteBuffer(bytes: data)) }
                }
                group.addTask {
                    for try await buffer in inbound { send(Data(buffer.readableBytesView)) }
                }
                defer { group.cancelAll() }
                try await group.next()
            }
        }
    }
}
