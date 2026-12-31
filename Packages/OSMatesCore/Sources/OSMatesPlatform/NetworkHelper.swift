import Darwin
import Foundation
import OSMatesApplication
import OSMatesDomain
import os

// osmates-net, the TCP/IP stack a VPN Compatible machine's connections end in, which opens them again with sockets of
// its own under App Sandbox (ADR-0300). osmatesd starts it, as it starts the render server: macOS gives a program the
// privacy grants of the one that starts it, and the worker asks for Accessibility.
public struct BundledNetworkHelperLauncher: NetworkHelperLauncher {
    public static let entitlements = [
        "com.apple.security.app-sandbox", "com.apple.security.network.client", "com.apple.security.network.server",
    ]

    private static let logger = Logger(subsystem: "com.osmates.OSMates", category: "network")

    private let executable: URL

    // The bundle scripts/build/embed-network-helper.sh makes in the worker's Helpers.
    public init(workerApplication: URL) {
        self.init(
            executable: workerApplication.appending(
                path: "Contents/Helpers/NetworkHelper.app/Contents/MacOS/osmates-net")
        )
    }

    init(executable: URL) {
        self.executable = executable
    }

    public func launch(guest: MACAddress) throws -> LaunchedNetworkHelper {
        guard ConfinedProgram.claims(executable, Self.entitlements) else { throw NetworkHelperError.unconfined }
        let frames = try Self.pair(SOCK_DGRAM, send: FrameSocketPair.sendBuffer, receive: FrameSocketPair.receiveBuffer)
        let handover = try Self.pair(SOCK_STREAM)
        let errors = try Self.errorPipe()
        typealias Network = VPNCompatibleNetwork
        let process: pid_t
        do {
            process = try ConfinedProgram.spawn(
                executable,
                [
                    "-subnet", Network.subnet, "-gateway", Network.gateway, "-guest", Network.guest,
                    "-subnet6", Network.ipv6Prefix, "-gateway6", Network.ipv6Gateway,
                    "-gateway-mac", Network.gatewayMACAddress, "-guest-mac", guest.description,
                ],
                environment: [:],
                descriptors: [
                    STDIN_FILENO: frames.theirs.fileDescriptor, 3: handover.theirs.fileDescriptor,
                    STDERR_FILENO: errors.theirs.fileDescriptor,
                ])
        } catch {
            throw NetworkHelperError.spawn(error.code.rawValue)
        }
        // Before anything reaps it: its number is no other process's yet.
        let startedAt = ProcessStart.of(process) ?? 0
        ConfinedProgram.reap(process, errors: errors.ours) { status in
            Self.logger.notice("Network helper \(process, privacy: .public) exited, \(status, privacy: .public)")
        }
        return LaunchedNetworkHelper(
            process: HelperProcess(process: process, startedAt: startedAt), frames: frames.ours,
            handover: handover.ours)
    }

    public func end(_ helper: HelperProcess) {
        guard ProcessStart.isRunning(helper.process, startedAt: helper.startedAt) else { return }
        kill(helper.process, SIGKILL)
    }

    private static func pair(_ kind: Int32, send: Int = 0, receive: Int = 0) throws(NetworkHelperError) -> (
        ours: FileHandle, theirs: FileHandle
    ) {
        var made: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, kind, 0, &made) == 0 else { throw .socket(errno) }
        let (ours, theirs) = try renumbered(made)
        for descriptor in [ours.fileDescriptor, theirs.fileDescriptor] {
            Sockets.configure(descriptor)
            if send > 0 { _ = Sockets.set(descriptor, SOL_SOCKET, SO_SNDBUF, Int32(send)) }
            if receive > 0 { _ = Sockets.set(descriptor, SOL_SOCKET, SO_RCVBUF, Int32(receive)) }
        }
        return (ours, theirs)
    }

    private static func errorPipe() throws(NetworkHelperError) -> (ours: FileHandle, theirs: FileHandle) {
        var made: [Int32] = [-1, -1]
        guard pipe(&made) == 0 else { throw .socket(errno) }
        return try renumbered(made)
    }

    // Numbered from 10, so that neither is one of the program's own numbers.
    private static func renumbered(_ made: [Int32]) throws(NetworkHelperError) -> (
        ours: FileHandle, theirs: FileHandle
    ) {
        let ends = made.map { fcntl($0, F_DUPFD_CLOEXEC, 10) }
        let failure = errno
        for descriptor in made { close(descriptor) }
        guard ends.allSatisfy({ $0 >= 0 }) else {
            for descriptor in ends where descriptor >= 0 { close(descriptor) }
            throw .socket(failure)
        }
        return (
            FileHandle(fileDescriptor: ends[0], closeOnDealloc: true),
            FileHandle(fileDescriptor: ends[1], closeOnDealloc: true)
        )
    }
}

public enum NetworkHelperError: Error, CustomStringConvertible {
    case socket(Int32)
    case spawn(Int32)
    case unconfined

    public var description: String {
        switch self {
        case .socket(let code): "no socket for the network helper: \(String(cString: strerror(code)))"
        case .spawn(let code): "the network helper did not start: \(String(cString: strerror(code)))"
        case .unconfined: "the network helper is not signed for App Sandbox"
        }
    }
}
