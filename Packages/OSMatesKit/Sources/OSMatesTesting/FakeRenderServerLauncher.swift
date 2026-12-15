import Foundation
import OSMatesApplication
import Synchronization

// Hands out sockets with nothing behind them, and records what it ended.
public final class FakeRenderServerLauncher: RenderServerLauncher {
    private let launches = Mutex<Int32>(0)
    private let endings = Mutex<[RenderServerIdentifier]>([])
    private let endCount = CountWatch()

    public init() {}

    public var launched: Int32 { launches.withLock { $0 } }
    public var ended: [RenderServerIdentifier] { endings.withLock { $0 } }

    public func launch() throws -> LaunchedRenderServer {
        let count = launches.withLock { count in
            count += 1
            return count
        }
        return LaunchedRenderServer(
            identifier: RenderServerIdentifier(process: 1000 + count, startedAt: 1), socket: .nullDevice)
    }

    public func end(_ server: RenderServerIdentifier) {
        let count = endings.withLock { ended in
            ended.append(server)
            return ended.count
        }
        endCount.set(count)
    }

    public func untilEnded(_ count: Int) async -> Bool {
        await endCount.until { $0 >= count }
    }
}
