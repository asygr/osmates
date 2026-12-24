import Darwin
import Foundation
import OSMatesDomain
import Testing

@testable import OSMatesPlatform

// A view's socket: whole messages by their header, a length past the cap ending it, writes that never wait.
@Suite(.timeLimit(.minutes(1))) struct ViewSocketTests {
    func pair(limit: Int = ViewSocket.defaultLimit) -> (ViewSocket, Int32) {
        var descriptors: [Int32] = [-1, -1]
        _ = socketpair(AF_UNIX, SOCK_STREAM, 0, &descriptors)
        var on: Int32 = 1
        setsockopt(descriptors[1], SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        return (
            ViewSocket(FileHandle(fileDescriptor: descriptors[0], closeOnDealloc: true), limit: limit), descriptors[1]
        )
    }

    func write(_ data: Data, to socket: Int32) {
        _ = data.withUnsafeBytes { Darwin.write(socket, $0.baseAddress, data.count) }
    }

    // As `ViewSocket.close()`. A process another test starts holds a copy of the descriptor for its first moments, so a
    // close alone may count later.
    func leave(_ socket: Int32) {
        shutdown(socket, SHUT_RDWR)
        close(socket)
    }

    @Test func messagesComeWholeHoweverTheBytesArrive() async throws {
        let (socket, peer) = pair()
        defer { close(peer) }
        let bytes = ViewMessage.mark(milliseconds: 250).encoded + ViewMessage.inputDone(through: 3).encoded
        write(bytes.prefix(3), to: peer)
        try await Task.sleep(for: .milliseconds(20))
        write(bytes.dropFirst(3), to: peer)

        var messages = socket.messages.makeAsyncIterator()
        #expect(
            try ViewMessage.decode(try #require(await messages.next()), from: .toViewer) == .mark(milliseconds: 250))
        #expect(try ViewMessage.decode(try #require(await messages.next()), from: .toViewer) == .inputDone(through: 3))
        socket.close()
    }

    @Test func aLengthPastTheCapEndsTheSocketFromItsHeader() async {
        let (socket, peer) = pair()
        defer { close(peer) }
        let length = UInt32(ViewMessage.maximumPayload + 1)
        write(
            Data([
                0x02, UInt8(length >> 24), UInt8(length >> 16 & 0xff), UInt8(length >> 8 & 0xff), UInt8(length & 0xff),
            ]), to: peer)

        var messages = socket.messages.makeAsyncIterator()
        #expect(await messages.next() == nil)
        #expect(socket.write(Data([1])) == nil, "closed")
    }

    // A full socket takes part of a write and says when it has room; nothing waits in the writer.
    @Test func aFullSocketTakesWhatItCanAndSaysWhenThereIsRoom() async throws {
        let (socket, peer) = pair()
        defer { close(peer) }
        let big = Data(repeating: 7, count: 4 << 20)
        let taken = try #require(socket.write(big))
        #expect(taken < big.count)
        let room = Task {
            await withCheckedContinuation { continuation in socket.whenWritable { continuation.resume() } }
        }
        var drained = [UInt8](repeating: 0, count: 1 << 20)
        _ = drained.withUnsafeMutableBytes { Darwin.read(peer, $0.baseAddress, $0.count) }
        await room.value
        socket.close()
    }

    // Nobody reads: the end is known all the same, behind what the other process still wrote.
    @Test func theOtherEndsCloseIsKnownAtOnce() {
        let (socket, peer) = pair()
        write(ViewMessage.mark(milliseconds: 1).encoded, to: peer)
        #expect(!socket.isClosed)
        leave(peer)
        #expect(socket.isClosed)

        let (own, other) = pair()
        defer { close(other) }
        own.close()
        #expect(own.isClosed)
    }

    // Its reader has stopped behind what waits, as in a worker that hangs.
    @Test func theCloseIsKnownBehindWhatWaits() async throws {
        let (socket, peer) = pair(limit: 5)
        for number in 0..<100 as Range<UInt64> { write(ViewMessage.mark(milliseconds: number).encoded, to: peer) }
        try await Task.sleep(for: .milliseconds(20))
        #expect(!socket.isClosed)
        leave(peer)
        #expect(socket.isClosed)
    }

    // A picture of a screen is larger than any view's message.
    @Test func aScreensPairTakesItsLargestMessage() async throws {
        let (local, remote) = try SocketPairs.screens()
        let other = SocketPairs.screen(remote)
        let message = ScreenLink.send(Data(repeating: 5, count: 8 << 20)).encoded
        let writing = Task {
            var rest = message
            while !rest.isEmpty, let count = local.write(rest) {
                rest = Data(rest.dropFirst(count))
                if count == 0 { try await Task.sleep(for: .milliseconds(1)) }
            }
        }
        var messages = other.messages.makeAsyncIterator()
        #expect(await messages.next() == message)
        try await writing.value
        local.close()
        #expect(other.isClosed)
        other.close()
    }
}
