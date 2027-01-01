import Darwin
import Foundation
import OSMatesApplication
import OSMatesDomain
import Synchronization

// Network helpers without a program: a test holds the program's ends of the sockets.
public final class FakeNetworkHelperLauncher: NetworkHelperLauncher {
    public struct Program: Sendable {
        public var frames: FileHandle
        public var handover: FileHandle
    }

    private let launches = Mutex<[(guest: MACAddress, proxy: ProxyAccess?, program: Program)]>([])
    private let endings = Mutex<[HelperProcess]>([])

    public init() {}

    public var programs: [Program] { launches.withLock { $0.map(\.program) } }
    public var guests: [MACAddress] { launches.withLock { $0.map(\.guest) } }
    public var proxies: [ProxyAccess?] { launches.withLock { $0.map(\.proxy) } }
    public var ended: [HelperProcess] { endings.withLock { $0 } }

    public func launch(guest: MACAddress, proxy: ProxyAccess?) throws -> LaunchedNetworkHelper {
        let frames = try Self.pair(SOCK_DGRAM)
        let handover = try Self.pair(SOCK_STREAM)
        let count = launches.withLock { launches in
            launches.append((guest, proxy, Program(frames: frames.1, handover: handover.1)))
            return launches.count
        }
        return LaunchedNetworkHelper(
            process: HelperProcess(process: 2000 + Int32(count), startedAt: 1), frames: frames.0, handover: handover.0)
    }

    public func end(_ helper: HelperProcess) {
        endings.withLock { $0.append(helper) }
    }

    private static func pair(_ kind: Int32) throws -> (FileHandle, FileHandle) {
        var ends: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, kind, 0, &ends) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        return (
            FileHandle(fileDescriptor: ends[0], closeOnDealloc: true),
            FileHandle(fileDescriptor: ends[1], closeOnDealloc: true)
        )
    }
}
