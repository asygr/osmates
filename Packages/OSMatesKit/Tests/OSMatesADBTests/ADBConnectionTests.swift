import Darwin
import Foundation
import OSMatesApplication
import OSMatesDomain
import Synchronization
import Testing

@testable import OSMatesADB

@Suite(.timeLimit(.minutes(1))) struct ADBConnectionTests {
    static let greeting = "device::ro.product.name=fake;features=shell_v2,cmd;"

    static func connect(_ handle: FileHandle, within limit: Duration = .seconds(20)) async throws -> ADBConnection {
        try await ADBConnection.connect(over: handle, within: limit, on: GuestDeadline())
    }

    // Sends `bytes` in answer to the host's greeting.
    static func greeted(with bytes: Data) async -> ServiceError? {
        let (handle, socket) = FakeADBD.pair()
        defer { close(socket) }
        FakeADBD.write(bytes, to: socket)
        shutdown(socket, SHUT_WR)
        return await #expect(throws: ServiceError.self) { _ = try await connect(handle) }
    }

    static func packet(_ command: ADBPacket.Command, _ first: UInt32, _ second: UInt32, _ payload: String) -> Data {
        ADBPacket(command: command, first: first, second: second, payload: Data(payload.utf8)).encoded
    }

    @Test func packetsReadBackInAnyPieces() throws {
        let packets = [
            ADBPacket(command: .connect, first: 1, second: 2, payload: Data("host::".utf8)),
            ADBPacket(command: .okay, first: 7, second: .max),
            ADBPacket(command: .write, first: 1, second: 1, payload: Data(repeating: 9, count: 5000)),
        ]
        let bytes = packets.reduce(Data()) { $0 + $1.encoded }
        for size in [1, 7, 24, 4096, bytes.count] {
            var reader = ADBPacketReader()
            var read: [ADBPacket] = []
            for start in stride(from: 0, to: bytes.count, by: size) {
                reader.append(bytes[start..<min(start + size, bytes.count)])
                while let packet = try reader.next() { read.append(packet) }
            }
            #expect(read == packets)
            #expect(reader.waiting == 0)
        }
    }

    @Test func theFirstMessageNamesTheVersionAndTheFeatures() async throws {
        let (handle, daemon) = FakeADBD.start { _ in nil }
        let connection = try await Self.connect(handle)
        let packets = daemon.packets.withLock(\.self)
        let hello = try #require(packets.first)
        #expect(hello.command == .connect)
        #expect(hello.first == 0x0100_0001)
        #expect(hello.second == 256 << 10)
        #expect(String(decoding: hello.payload, as: UTF8.self) == "host::features=shell_v2,stat_v2,delayed_ack")
        #expect(connection.banner?.features == ["shell_v2", "cmd", "stat_v2", "delayed_ack"])
        #expect(connection.lastHeard != nil)
    }

    @Test func anAuthenticationRequestIsRefusedInWords() async {
        let error = await Self.greeted(with: Self.packet(.authenticate, 1, 0, String(repeating: "t", count: 20)))
        #expect(error?.description.contains("asks for adb authentication") == true)
        let tls = await Self.greeted(with: Self.packet(.startTLS, 0x0100_0000, 0, ""))
        #expect(tls?.description.contains("TLS") == true)
    }

    @Test(arguments: [
        Data(repeating: 0x41, count: 24),
        Data(repeating: 0, count: 24),
        // The magic isn't the command's.
        ADBConnectionTests.packet(.connect, 0x0100_0001, 4096, greeting).prefix(20) + Data(repeating: 1, count: 100),
        ADBConnectionTests.packet(.connect, 0x0100_0001, 4096, greeting).prefix(30),
        Data(),
        ADBConnectionTests.packet(.connect, 0x0100_0000, 4096, greeting),
        ADBConnectionTests.packet(.connect, 0x0100_0001, 100, greeting),
        ADBConnectionTests.packet(.connect, 0x0100_0001, 4096, "recovery::features=shell_v2"),
        ADBConnectionTests.packet(.connect, 0x0100_0001, 4096, "device::features=cmd"),
        ADBConnectionTests.packet(.open, 1, 0, "tcp:1"),
        ADBConnectionTests.packet(.write, 1, 1, "x"),
    ]) func aGreetingOutOfTheProtocolFails(_ bytes: Data) async {
        #expect(await Self.greeted(with: bytes) != nil)
    }

    @Test func aMessageTooLargeIsRefusedByItsHeader() throws {
        var header = ADBPacket(command: .write, first: 1, second: 1).encoded
        header.replaceSubrange(12..<16, with: [1, 0, 4, 0])
        var reader = ADBPacketReader()
        reader.append(header)
        #expect(throws: ADBProtocolError.self) { _ = try reader.next() }
    }

    @Test func aGuestThatNeverGreetsRunsOut() async {
        let (handle, socket) = FakeADBD.pair()
        defer { close(socket) }
        let error = await #expect(throws: ServiceError.self) {
            _ = try await Self.connect(handle, within: .milliseconds(200))
        }
        #expect(error?.description.contains("didn't answer") == true)
    }

    @Test(arguments: [true, false]) func manyStreamsCarryMoreThanTheirWindowsAtOnce(_ delaysAcks: Bool) async throws {
        let (handle, _) = FakeADBD.start(delaysAcks: delaysAcks) { name in
            guard name == "echo:" else { return nil }
            return { stream in
                while case let data = stream.read(), !data.isEmpty { stream.write(data) }
            }
        }
        let connection = try await Self.connect(handle)
        let size = 3 * ADBConnection.window + 12345
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<16 {
                group.addTask {
                    let sent = Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ index) })
                    let stream = try await connection.open("echo:")
                    async let written: Void = stream.write(sent)
                    let read = try await stream.read(exactly: size)
                    try await written
                    #expect(read == sent)
                }
            }
            try await group.waitForAll()
        }
        #expect(connection.isConnected)
    }

    @Test(arguments: [true, false]) func aReaderThatStopsHoldsTheGuest(_ delaysAcks: Bool) async throws {
        let sent = Mutex(0)
        let (handle, _) = FakeADBD.start(delaysAcks: delaysAcks) { _ in
            { stream in
                while stream.write(Data(count: 64 << 10)) { sent.withLock { $0 += 64 << 10 } }
            }
        }
        let connection = try await Self.connect(handle)
        let stream = try await connection.open("flood:")
        try await Task.sleep(for: .milliseconds(300))
        #expect(sent.withLock(\.self) <= ADBConnection.window + ADBPacketReader.maximumPayload)
        #expect(try await stream.read(exactly: 4 << 20).count == 4 << 20)
        stream.close()
        #expect(connection.isConnected)
    }

    @Test func aRefusedServiceLeavesTheConnection() async throws {
        let (handle, _) = FakeADBD.start { name in
            guard name == "yes:" else { return nil }
            return { stream in stream.write(Data("ok".utf8)) }
        }
        let connection = try await Self.connect(handle)
        await #expect(throws: ADBStreamError.refused) { _ = try await connection.open("no:") }
        let stream = try await connection.open("yes:")
        #expect(try await stream.read(exactly: 2) == Data("ok".utf8))
        #expect(try await stream.read() == nil)
    }

    @Test func aStreamTheGuestClosesMidwayEndsAfterWhatItSent() async throws {
        let (handle, _) = FakeADBD.start { _ in
            { stream in
                _ = stream.read(upTo: 10)
                stream.write(Data("partial".utf8))
            }
        }
        let connection = try await Self.connect(handle)
        let stream = try await connection.open("cut:")
        await #expect(throws: ADBStreamError.closed) {
            while true { try await stream.write(Data(count: 1 << 20)) }
        }
        #expect(try await stream.read() == Data("partial".utf8))
        #expect(try await stream.read() == nil)
        #expect(connection.isConnected)
    }

    @Test func aStreamGivenUpOnAsItOpensIsClosedInTheGuest() async throws {
        let (handle, socket) = FakeADBD.pair()
        defer { close(socket) }
        FakeADBD.write(Self.packet(.connect, 0x0100_0001, 1 << 20, Self.greeting), to: socket)
        let connection = try await Self.connect(handle)
        let opening = Task { try await connection.open("slow:") }
        let host = await Task.detached {
            _ = FakeADBD.read(24 + 43, from: socket)
            return FakeADBD.read(24 + 6, from: socket)
        }.value
        let id = try #require(host).littleEndian(UInt32.self, at: 4)
        opening.cancel()
        _ = await opening.result
        FakeADBD.write(Self.packet(.okay, 77, id, ""), to: socket)
        let answer = try #require(await Task.detached { FakeADBD.read(24, from: socket) }.value)
        #expect(answer.littleEndian(UInt32.self, at: 0) == ADBPacket.Command.close.rawValue)
        #expect(answer.littleEndian(UInt32.self, at: 4) == id)
        #expect(answer.littleEndian(UInt32.self, at: 8) == 77)
    }

    // Each is sent on an open stream, whose ids are 1 at the host and 1001 at the guest.
    @Test(arguments: [
        ADBConnectionTests.packet(.write, 1002, 1, "x"),
        ADBConnectionTests.packet(.okay, 1002, 1, "abcd"),
        ADBConnectionTests.packet(.okay, 1001, 1, "abc"),
        ADBPacket(command: .okay, first: 1001, second: 1, payload: Data(repeating: 0xFF, count: 4)).encoded,
        ADBConnectionTests.packet(.open, 5, 0, "tcp:80"),
        ADBConnectionTests.packet(.connect, 0x0100_0001, 1 << 20, greeting),
        Data(repeating: 0xEE, count: 64),
        // Past the window, which nobody read from.
        (0..<6).reduce(Data()) { bytes, _ in
            bytes + ADBPacket(command: .write, first: 1001, second: 1, payload: Data(count: 256 << 10)).encoded
        },
    ]) func aMessageOutOfTheProtocolClosesTheConnection(_ bytes: Data) async throws {
        let (handle, daemon) = FakeADBD.start { _ in { $0.waitForEnd() } }
        let connection = try await Self.connect(handle)
        let stream = try await connection.open("quiet:")
        daemon.send(bytes)
        await #expect(throws: ServiceError.self) {
            while true { try await stream.write(Data([1])) }
        }
        #expect(!connection.isConnected)
        await #expect(throws: ServiceError.self) { _ = try await connection.open("quiet:") }
    }

    @Test func messagesForStreamsAlreadyClosedAreIgnored() async throws {
        let (handle, daemon) = FakeADBD.start { _ in { $0.write(Data([1])) } }
        let connection = try await Self.connect(handle)
        daemon.send(.write, 9, 999, Data([1]))
        daemon.send(.close, 9, 999)
        daemon.send(.okay, 9, 999)
        let stream = try await connection.open("one:")
        #expect(try await stream.read(exactly: 1) == Data([1]))
    }

    @Test func hangingUpFailsWhatWaits() async throws {
        let (handle, daemon) = FakeADBD.start { _ in { $0.waitForEnd() } }
        let connection = try await Self.connect(handle)
        let stream = try await connection.open("quiet:")
        let read = Task { try await stream.read() }
        daemon.hangUp()
        await #expect(throws: ServiceError.self) { _ = try await read.value }
        #expect(!connection.isConnected)
    }

    @Test func shellPartsReadBackInAnyPieces() throws {
        var bytes = Data([1, 3, 0, 0, 0]) + Data("out".utf8) + Data([2, 0, 0, 0, 0])
        bytes += Data([2, 2, 0, 0, 0]) + Data("er".utf8) + Data([3, 1, 0, 0, 0, 42])
        for size in 1...bytes.count {
            var reader = ADBShellReader()
            var output = Data()
            var error = Data()
            var status: UInt8?
            for start in stride(from: 0, to: bytes.count, by: size) {
                for event in try reader.read(Data(bytes[start..<min(start + size, bytes.count)])) {
                    switch event {
                    case .output(let part): output += part
                    case .error(let part): error += part
                    case .exit(let code): status = code
                    }
                }
            }
            #expect((output, error, status) == (Data("out".utf8), Data("er".utf8), 42))
        }
        for broken in [[UInt8(0), 0, 0, 0, 0], [9, 1, 0, 0, 0, 1], [3, 0, 0, 0, 0], [3, 2, 0, 0, 0, 1, 1]] {
            var reader = ADBShellReader()
            #expect(throws: ADBProtocolError.self) { _ = try reader.read(Data(broken)) }
        }
    }
}
