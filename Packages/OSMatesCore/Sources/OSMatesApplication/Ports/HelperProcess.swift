// A program osmatesd started for a worker, in a process group of its own.
public struct HelperProcess: Codable, Hashable, Sendable {
    public var process: Int32
    // In microseconds since 1970, which tells it from a later process of its number.
    public var startedAt: Int64

    public init(process: Int32, startedAt: Int64) {
        self.process = process
        self.startedAt = startedAt
    }
}
