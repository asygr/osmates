// What a guest can make the worker hold and wait for (ADR-0293).
enum PrintLimits {
    static let document = 512 << 20
    static let waitingJobs = 20
    static let waitingBytes = 1 << 30
    // What stays free on the Mac's disk beside a job.
    static let freeSpace = Int64(2) << 30
    static let settledJobs = 50
    // Of a refused document, read so that the guest gets the answer rather than a reset.
    static let drained = 16 << 20
}
