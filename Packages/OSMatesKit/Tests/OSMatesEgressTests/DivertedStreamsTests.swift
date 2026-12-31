import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesExpectations
import OSMatesTesting
import Synchronization
import Testing

@testable import OSMatesEgress

// The filter in front of a network whose stack is another program's (ADR-0300): its diverted flows go to that program's
// listeners, and what they took comes back as streams.
@Suite(.timeLimit(.minutes(1))) struct DivertedStreamsTests {
    final class Program: Sendable {
        struct Handlers {
            var listening: @Sendable (UInt16, Bool) -> Void
            var accepted: @Sendable (any HostStream) -> Void
        }

        let handlers = Mutex<Handlers?>(nil)

        var streams: DivertedStreams {
            DivertedStreams(
                start: { [self] listening, accepted in
                    handlers.withLock { $0 = Handlers(listening: listening, accepted: accepted) }
                    listening(40001, false)
                },
                stop: { [self] in handlers.withLock { $0 = nil } })
        }

        func accept(_ stream: any HostStream) {
            handlers.withLock { $0 }?.accepted(stream)
        }
    }

    // What the guest sends is `incoming`; reads after it wait for the close.
    final class Stream: HostStream {
        private struct State {
            var written = Data()
            var closed: Bool?
        }

        let peer: HostPeer
        private let incoming: AsyncStream<Data>
        private let guest: AsyncStream<Data>.Continuation
        private let state = Mutex(State())

        init(port: UInt16) {
            peer = HostPeer(address: IPAddress("192.168.65.2")!, port: port)
            (incoming, guest) = AsyncStream.makeStream()
        }

        func send(_ bytes: [UInt8]) { guest.yield(Data(bytes)) }
        func finish() { guest.finish() }
        var written: Data { state.withLock { $0.written } }
        // Whether it closed with a reset, nil while it is open.
        var closed: Bool? { state.withLock { $0.closed } }

        func read(upTo count: Int) async throws -> Data? {
            for await data in incoming { return data }
            return nil
        }
        func write(_ data: Data) async throws {
            // A short wait shows writes that overtake each other.
            if data.count < 200 { try await Task.sleep(for: .milliseconds(5)) }
            state.withLock { $0.written += data }
        }
        func finishWriting() async {}
        func close(reset: Bool) {
            state.withLock { $0.closed = $0.closed ?? reset }
            guest.finish()
        }
    }

    private struct Run {
        var filter: EgressFilter
        var link: FakeLink
        var port: FrameLink
        var program: Program

        func divert(from guestPort: UInt16) throws {
            link.clear()
            let syn = TestFrames.tcp(
                from: .v4(0xC0A8_4102), to: TestFrames.address("8.8.8.8"),
                TestFrames.TCP(sourcePort: guestPort, destinationPort: 53, flags: [.syn]))
            syn.withUnsafeBytes { port.write([$0]) }
            let sent = try #require(link.frames.first.flatMap(TestFrames.parsed)?.tcp)
            #expect(link.frames.count == 1 && sent.destinationPort == 40001, "to the program's listener")
        }
    }

    private func run() throws -> Run {
        let filter = EgressFilter(machine: VirtualMachineID(), resolver: FakeResolver(), routeMTU: FakeHostRouteMTU())
        filter.apply(EgressPolicy(mode: .allowlist, rules: [try EgressRule("example.com")]))
        let link = FakeLink()
        let program = Program()
        let made = filter.port(network: TestFrames.network, upstream: link.link, streams: program.streams)
        made.activate()
        let request = TestFrames.dhcpRequest(from: .v4(0), to: .v4(0xFFFF_FFFF), destinationMAC: .broadcast)
        request.withUnsafeBytes { made.link.write([$0]) }
        let ack = TestFrames.dhcp(type: 5, address: 0xC0A8_4102, from: TestFrames.gateway4)
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 2048, alignment: 1)
        defer { buffer.deallocate() }
        ack.withUnsafeBytes { buffer.copyMemory(from: $0) }
        _ = filter.fromNetwork([buffer], lengths: [ack.count], generation: filter.generation)
        try #require(filter.state.withLock { $0.guardian?.lease } == 0xC0A8_4102)
        return Run(filter: filter, link: link, port: made.link, program: program)
    }

    @Test func answersDNSOnTheStreamInOrderAndClosesItWithTheRun() async throws {
        let run = try run()
        defer { run.filter.stop() }
        try run.divert(from: 40100)
        let stream = Stream(port: 40100)
        run.program.accept(stream)
        let query = TestFrames.query("example.org")
        for _ in 0..<3 { stream.send([0, UInt8(query.count)] + query) }
        try await eventually {
            var rest = Array(stream.written)
            var answers = 0
            while rest.count > 2, rest.count >= 2 + Int(rest[0]) << 8 | Int(rest[1]) {
                let length = Int(rest[0]) << 8 | Int(rest[1])
                guard rest.count >= 2 + length else { break }
                let message = try? DNSMessage.parse(Array(rest[2..<2 + length]))
                #expect(message?.responseCode == 3)
                rest.removeFirst(2 + length)
                answers += 1
            }
            return answers == 3
        }
        run.filter.stop()
        try await eventually { stream.closed != nil }
        #expect(run.program.handlers.withLock { $0 == nil })
    }

    @Test func resetsAStreamTheFilterDidNotDivert() async throws {
        let run = try run()
        defer { run.filter.stop() }
        let stranger = Stream(port: 40101)
        run.program.accept(stranger)
        try await eventually { stranger.closed == true }
        #expect(stranger.written.isEmpty)
    }

    // Closing a socket pair carries no reset, so the guest gets one as a frame.
    @Test func aResetReachesTheGuestAsAFrame() async throws {
        let run = try run()
        defer { run.filter.stop() }
        try run.divert(from: 40102)
        run.filter.resetDiverted(guest: .v4(0xC0A8_4102), port: 40102)
        let room = UnsafeMutableRawBufferPointer.allocate(byteCount: 65550, alignment: 16)
        defer { room.deallocate() }
        let lengths = run.port.read([room])
        let length = try #require(lengths.first)
        let segment = try #require(TestFrames.parsed(Array(room[0..<length]))?.tcp)
        #expect(segment.destinationPort == 40102 && segment.sourcePort == 53 && segment.flags.contains(.rst))
    }
}
