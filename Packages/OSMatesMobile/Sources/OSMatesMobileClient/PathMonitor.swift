import Network
import OSMatesMobileApplication

public struct PathMonitor: NetworkPaths {
    public init() {}

    public func changes() -> AsyncStream<NetworkPath> {
        AsyncStream { continuation in
            let task = Task {
                for await path in NWPathMonitor() {
                    continuation.yield(
                        NetworkPath(
                            isSatisfied: path.status == .satisfied, interfaces: path.availableInterfaces.map(\.name)))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
