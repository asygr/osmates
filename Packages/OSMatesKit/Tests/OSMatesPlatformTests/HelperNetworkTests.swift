import Darwin
import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesExpectations
import OSMatesTesting
import Synchronization
import Testing

@testable import OSMatesPlatform

// The worker's side of a VPN Compatible run's helper (ADR-0300), with a test in the helper's place, then with osmates-net
// itself, signed as the app carries it.
@Suite(.timeLimit(.minutes(1))) struct HelperNetworkTests {
    static let guest = MACAddress("5a:94:ef:e4:0c:ee")!
    let launcher = FakeNetworkHelperLauncher()

    private func start() async throws -> HelperNetwork {
        try await HelperNetwork.start(retries: [.zero, .milliseconds(20)]) { [launcher] in
            try launcher.launch(guest: Self.guest, proxy: nil)
        }
    }

    static func write(_ bytes: [UInt8], to network: HelperNetwork) {
        bytes.withUnsafeBytes { network.write([$0]) }
    }

    static func read(_ network: HelperNetwork, buffers count: Int = 4) -> [[UInt8]] {
        let room = UnsafeMutableRawBufferPointer.allocate(byteCount: count * 1514, alignment: 16)
        defer { room.deallocate() }
        let buffers = (0..<count).map { UnsafeMutableRawBufferPointer(rebasing: room[$0 * 1514..<($0 + 1) * 1514]) }
        return zip(buffers, network.read(into: buffers)).map { Array($0.0[0..<$0.1]) }
    }

    static func message(_ kind: UInt8, _ family: UInt8, port: UInt16, _ address: [UInt8] = []) -> Data {
        Data([kind, family, UInt8(port >> 8), UInt8(port & 0xFF)] + address)
            + Data(count: 16 - address.count)
    }

    static func hand(_ message: Data, _ descriptor: Int32, over socket: FileHandle) throws {
        let header = (MemoryLayout<cmsghdr>.size + 3) & ~3
        var control = [UInt8](repeating: 0, count: header + 4)
        var bytes = Array(message)
        let sent = control.withUnsafeMutableBytes { control in
            control.storeBytes(
                of: cmsghdr(cmsg_len: socklen_t(control.count), cmsg_level: SOL_SOCKET, cmsg_type: SCM_RIGHTS),
                as: cmsghdr.self)
            control.storeBytes(of: descriptor, toByteOffset: header, as: Int32.self)
            return bytes.withUnsafeMutableBytes { bytes in
                var vector = iovec(iov_base: bytes.baseAddress, iov_len: bytes.count)
                return withUnsafeMutablePointer(to: &vector) { vector in
                    var message = msghdr(
                        msg_name: nil, msg_namelen: 0, msg_iov: vector, msg_iovlen: 1,
                        msg_control: control.baseAddress, msg_controllen: socklen_t(control.count), msg_flags: 0)
                    return sendmsg(socket.fileDescriptor, &message, 0)
                }
            }
        }
        try #require(sent == message.count, "errno \(errno)")
    }

    @Test func carriesFramesBothWaysAndCallsForEachThatWaits() async throws {
        let network = try await start()
        defer { network.stop() }
        let program = try #require(launcher.programs.first).frames.fileDescriptor
        Self.write([1, 2, 3], to: network)
        var frame = [UInt8](repeating: 0, count: 1514)
        #expect(recv(program, &frame, frame.count, 0) == 3 && frame.prefix(3) == [1, 2, 3])

        let calls = Mutex(0)
        network.onReadable { calls.withLock { $0 += 1 } }
        for expected in 1...3 {
            let sent = [UInt8](repeating: UInt8(expected), count: 60)
            #expect(send(program, sent, sent.count, 0) == 60)
            try await eventually { calls.withLock { $0 } == expected }
            // One call however long the frame waits.
            try await Task.sleep(for: .milliseconds(20))
            #expect(calls.withLock { $0 } == expected)
            #expect(Self.read(network) == [sent])
        }
        network.onReadable(nil)
        #expect(send(program, frame, 60, 0) == 60)
        try await Task.sleep(for: .milliseconds(50))
        #expect(calls.withLock { $0 } == 3)
    }

    @Test func namesTheListenersToWhoFollowsLaterAndHandsConnectionsOver() async throws {
        let network = try await start()
        defer { network.stop() }
        let handover = try #require(launcher.programs.first).handover
        try handover.write(contentsOf: Self.message(0, 4, port: 40001))
        try handover.write(contentsOf: Self.message(0, 6, port: 40002))
        try await Task.sleep(for: .milliseconds(50))
        let ports = Mutex<[Bool: UInt16]>([:])
        let streams = Mutex<[any HostStream]>([])
        network.follow(
            listening: { port, ipv6 in ports.withLock { $0[ipv6] = port } },
            accepted: { stream in streams.withLock { $0.append(stream) } })
        #expect(ports.withLock { $0 } == [false: 40001, true: 40002])

        var pair: [Int32] = [-1, -1]
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
        let far = FileHandle(fileDescriptor: pair[1], closeOnDealloc: true)
        try Self.hand(Self.message(1, 4, port: 50123, [192, 168, 127, 2]), pair[0], over: handover)
        #expect(try handover.read(upToCount: 1)?.count == 1)
        close(pair[0])
        try await eventually { streams.withLock { $0.count } == 1 }
        let stream = try #require(streams.withLock { $0.first })
        #expect(stream.peer == HostPeer(address: IPAddress("192.168.127.2")!, port: 50123))
        try far.write(contentsOf: Data("hello".utf8))
        #expect(try await stream.read(upTo: 100) == Data("hello".utf8))
        try await stream.write(Data("back".utf8))
        #expect(try far.read(upToCount: 4) == Data("back".utf8))
        stream.close(reset: false)
    }

    @Test func aHelperThatEndsGetsASuccessorOnTheSameLink() async throws {
        let network = try await start()
        defer { network.stop() }
        let calls = Mutex(0)
        let ports = Mutex<[UInt16]>([])
        network.onReadable { calls.withLock { $0 += 1 } }
        network.follow(listening: { port, _ in ports.withLock { $0.append(port) } }, accepted: { _ in })
        shutdown(try #require(launcher.programs.first).handover.fileDescriptor, SHUT_RDWR)
        try await eventually { launcher.programs.count == 2 }
        let successor = launcher.programs[1]
        try successor.handover.write(contentsOf: Self.message(0, 4, port: 40009))
        try await eventually { ports.withLock { $0 } == [40009] }
        let frame = [UInt8](repeating: 7, count: 60)
        #expect(send(successor.frames.fileDescriptor, frame, 60, 0) == 60)
        try await eventually { calls.withLock { $0 } == 1 }
        #expect(Self.read(network) == [frame])
    }

    @Test func helpersThatEndAsTheyStartWaitLongerEachTime() async throws {
        let launches = Mutex(0)
        let network = try await HelperNetwork.start(retries: [.zero, .milliseconds(10), .seconds(60)]) { [launcher] in
            launches.withLock { $0 += 1 }
            let launched = try launcher.launch(guest: Self.guest, proxy: nil)
            shutdown(try #require(launcher.programs.last).handover.fileDescriptor, SHUT_RDWR)
            return launched
        }
        defer { network.stop() }
        try await eventually { launches.withLock { $0 } == 3 }
        try await Task.sleep(for: .milliseconds(200))
        #expect(launches.withLock { $0 } == 3)
    }

    @Test func aHelperThatRanForAWhileGetsItsSuccessorAtOnce() async throws {
        let network = try await HelperNetwork.start(retries: [.zero, .seconds(60)], settled: .zero) { [launcher] in
            try launcher.launch(guest: Self.guest, proxy: nil)
        }
        defer { network.stop() }
        for count in 1...3 {
            try await eventually { launcher.programs.count == count }
            shutdown(launcher.programs[count - 1].handover.fileDescriptor, SHUT_RDWR)
        }
        try await eventually { launcher.programs.count == 4 }
    }

    @Test func stoppingEndsTheHelpersSocketsAndStartsNone() async throws {
        let network = try await start()
        let program = try #require(launcher.programs.first)
        network.stop()
        #expect(try program.handover.read(upToCount: 1)?.isEmpty ?? true)
        try await Task.sleep(for: .milliseconds(100))
        #expect(launcher.programs.count == 1)
        #expect(Self.read(network).isEmpty)
    }

    // MARK: - Proxy (ADR-0301)

    @Test func tellsWhatIsWrongWithTheProxyOncePerChange() async throws {
        let network = try await start()
        defer { network.stop() }
        let handover = try #require(launcher.programs.first).handover
        let told = Mutex<[ProxyProblem?]>([])
        network.followProxy { problem in told.withLock { $0.append(problem) } }
        #expect(told.withLock { $0 } == [nil])
        for kind: UInt8 in [0, 1, 1, 3, 2, 0] { try handover.write(contentsOf: Self.message(2, kind, port: 0)) }
        try await eventually { told.withLock { $0.count } == 5 }
        #expect(told.withLock { $0 } == [nil, .unreachable, .refusesSignIn, .notOfKind, nil])
    }

    // The program's end of the socket comes with the address, and a connection it never made ends.
    @Test func opensAConnectionThroughTheProgram() async throws {
        let network = try await start()
        defer { network.stop() }
        let handover = try #require(launcher.programs.first).handover
        let stream = try #require(network.connect(to: IPAddress("198.18.0.1")!, port: 443))
        let (message, socket) = try Self.takeSocket(from: handover)
        #expect(message == [1, 4, 1, 187, 198, 18, 0, 1] + [UInt8](repeating: 0, count: 12))
        try handover.write(contentsOf: Self.message(3, 0, port: 0))
        try await stream.write(Data("hello".utf8))
        #expect(try socket.read(upToCount: 5) == Data("hello".utf8))
        try socket.write(contentsOf: Data("back".utf8))
        #expect(try await stream.read(upTo: 100) == Data("back".utf8))
        try socket.close()
        #expect(try await stream.read(upTo: 100) == nil)
        stream.close(reset: false)
    }

    @Test func opensNoConnectionOnceStopped() async throws {
        let network = try await start()
        network.stop()
        #expect(network.connect(to: IPAddress("198.18.0.1")!, port: 443) == nil)
    }

    static func takeSocket(from handover: FileHandle) throws -> ([UInt8], FileHandle) {
        let header = (MemoryLayout<cmsghdr>.size + 3) & ~3
        var control = [UInt8](repeating: 0, count: header + 4)
        var bytes = [UInt8](repeating: 0, count: 20)
        let received = control.withUnsafeMutableBytes { control in
            bytes.withUnsafeMutableBytes { bytes in
                var vector = iovec(iov_base: bytes.baseAddress, iov_len: bytes.count)
                return withUnsafeMutablePointer(to: &vector) { vector in
                    var message = msghdr(
                        msg_name: nil, msg_namelen: 0, msg_iov: vector, msg_iovlen: 1,
                        msg_control: control.baseAddress, msg_controllen: socklen_t(control.count), msg_flags: 0)
                    return recvmsg(handover.fileDescriptor, &message, MSG_WAITALL)
                }
            }
        }
        try #require(received == 20, "errno \(errno)")
        let socket = control.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: header, as: Int32.self) }
        return (bytes, FileHandle(fileDescriptor: socket, closeOnDealloc: true))
    }

    @Test(arguments: [[2, 4], [0, 5], [1, 4]] as [[UInt8]]) func endsOnWhatNoHelperSends(_ start: [UInt8]) {
        #expect(HandoverMessage(start + [UInt8](repeating: 0, count: 18), socket: nil) == nil)
    }

    // MARK: - osmates-net

    static let repository = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func bundled(in folder: URL) throws -> URL {
        let worker = folder.appending(path: "Worker.app")
        let helpers = worker.appending(path: "Contents/Helpers")
        try FileManager.default.createDirectory(at: helpers, withIntermediateDirectories: true)
        let embed = Process()
        embed.executableURL = Self.repository.appending(path: "scripts/build/embed-network-helper.sh")
        embed.arguments = [
            Self.repository.appending(path: "Packages/OSMatesKit/Frameworks/NetworkHelper/osmates-net").path,
            helpers.appending(path: "NetworkHelper.app").path, "com.osmates.OSMates.NetworkHelper.Tests",
        ]
        embed.standardError = FileHandle.nullDevice
        try embed.run()
        embed.waitUntilExit()
        try #require(embed.terminationStatus == 0, "make network-helper builds it")
        return worker
    }

    @Test func theBundledHelperAnswersForItsGatewayAndEndsWithItsWorker() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "network-helper-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let launcher = BundledNetworkHelperLauncher(workerApplication: try bundled(in: folder))
        let launched = try launcher.launch(guest: Self.guest, proxy: nil)
        let network = try await HelperNetwork.start(retries: [.seconds(60)]) { launched }
        let ports = Mutex<[Bool: UInt16]>([:])
        network.follow(listening: { port, ipv6 in ports.withLock { $0[ipv6] = port } }, accepted: { _ in })
        try await eventually { ports.withLock { $0.count } == 2 }

        // An ARP request for the gateway.
        let gatewayMAC = MACAddress(VPNCompatibleNetwork.gatewayMACAddress)!.bytes
        let request: [UInt8] =
            [UInt8](repeating: 0xFF, count: 6) + Self.guest.bytes + [8, 6, 0, 1, 8, 0, 6, 4, 0, 1] + Self.guest.bytes
            + [192, 168, 127, 2] + [UInt8](repeating: 0, count: 6) + [192, 168, 127, 1]
        let replies = Mutex<[[UInt8]]>([])
        network.onReadable {
            let frames = Self.read(network)
            replies.withLock { $0 += frames }
        }
        Self.write(request, to: network)
        try await eventually {
            replies.withLock { $0.contains { $0.count >= 42 && $0[12...13] == [8, 6] && $0[21] == 2 } }
        }
        let reply = try #require(replies.withLock { $0.first { $0.count >= 42 && $0[12...13] == [8, 6] } })
        #expect(Array(reply[22..<28]) == gatewayMAC && Array(reply[28..<32]) == [192, 168, 127, 1])

        #expect(ProcessStart.isRunning(launched.process.process, startedAt: launched.process.startedAt))
        network.stop()
        try await eventually {
            !ProcessStart.isRunning(launched.process.process, startedAt: launched.process.startedAt)
        }
    }

    @Test func refusesAHelperMacOSWouldNotConfine() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "network-helper-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let worker = try bundled(in: folder)
        let sign = Process()
        sign.executableURL = URL(filePath: "/usr/bin/codesign")
        sign.arguments = ["--force", "--sign", "-", worker.appending(path: "Contents/Helpers/NetworkHelper.app").path]
        sign.standardError = FileHandle.nullDevice
        try sign.run()
        sign.waitUntilExit()
        #expect(throws: NetworkHelperError.self) {
            try BundledNetworkHelperLauncher(workerApplication: worker).launch(guest: Self.guest, proxy: nil)
        }
    }
}
