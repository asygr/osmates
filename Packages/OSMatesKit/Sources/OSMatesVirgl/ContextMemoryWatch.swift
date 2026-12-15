import Darwin
import Foundation
import Metal
import OSMatesPlatform
import os

// Ends the largest of a machine's contexts when together they hold more of the Mac's memory than they may. The worker
// watches, as App Sandbox refuses the render server its own contexts' footprints (ADR-0254).
final class ContextMemoryWatch: @unchecked Sendable {
    // What eight threads of one process that only touch new pages take in a second on an M4 Pro. The next reading comes
    // before the contexts could pass the limit at that rate.
    private static let fastestGrowth = Double(50 << 30)
    private static let readings = 0.01...0.25
    private static let loggedEnds = 20
    private static let logger = Logger(subsystem: "com.osmates.OSMates", category: "gpu")

    private let limit: UInt64
    private let queue = DispatchQueue(label: "com.osmates.gpu.context-memory", qos: .userInitiated)
    // These three on `queue`.
    private var isReading = false
    // Contexts it ended that are still giving their memory back.
    private var ended: [pid_t: Int64] = [:]
    private var ends = 0

    init(limit: UInt64) {
        self.limit = limit
    }

    // After each context's creation; it reads until none is left. `contexts` gives the processes that still run, with
    // when each started.
    func start(_ contexts: @escaping @Sendable () -> [pid_t: Int64]) {
        queue.async { [self] in
            guard !isReading else { return }
            isReading = true
            read(contexts)
        }
    }

    private func read(_ contexts: @escaping @Sendable () -> [pid_t: Int64]) {
        let running = contexts()
        guard !running.isEmpty else {
            isReading = false
            return
        }
        ended = ended.filter { running[$0.key] == $0.value }
        let footprints = running.filter { ended[$0.key] == nil }
            .reduce(into: [pid_t: UInt64]()) { $0[$1.key] = Self.footprint(of: $1.key) }
        let held = footprints.values.reduce(0, +)
        if held > limit, let largest = footprints.max(by: { $0.value < $1.value }), let started = running[largest.key] {
            end(largest.key, started: started, footprint: largest.value, held: held)
        }
        let room = Double(limit - min(held, limit))
        let wait = min(max(room / Self.fastestGrowth, Self.readings.lowerBound), Self.readings.upperBound)
        queue.asyncAfter(deadline: .now() + wait) { [weak self] in self?.read(contexts) }
    }

    private func end(_ context: pid_t, started: Int64, footprint: UInt64, held: UInt64) {
        guard RenderServerProcess.isRunning(context, started: started) else { return }
        kill(context, SIGKILL)
        ended[context] = started
        ends += 1
        guard ends <= Self.loggedEnds else { return }
        Self.logger.error(
            """
            Ended the graphics context of process \(context, privacy: .public), which held \
            \(footprint >> 20, privacy: .public) MiB: the machine's contexts held \(held >> 20, privacy: .public) MiB \
            and may hold \(self.limit >> 20, privacy: .public) MiB
            """)
    }

    static func footprint(of process: pid_t) -> UInt64? {
        var usage = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(process, RUSAGE_INFO_V4, $0) }
        }
        return result == 0 ? usage.ri_phys_footprint : nil
    }
}

extension RenderServer {
    private static let forMacOS: UInt64 = 4 << 30
    // A game on a Mac whose memory the guest takes most of still starts.
    private static let leastContextMemory: UInt64 = 2 << 30

    // What a machine's contexts may hold in the Mac's memory together: what the guest and macOS leave, and no more than
    // Metal's working set, past which the GPU slows down.
    public static func contextMemory(
        guest: UInt64, physical: UInt64 = ProcessInfo.processInfo.physicalMemory,
        workingSet: UInt64? = MTLCreateSystemDefaultDevice()?.recommendedMaxWorkingSetSize
    ) -> UInt64 {
        let (taken, overflow) = guest.addingReportingOverflow(forMacOS)
        let left = overflow || taken > physical ? 0 : physical - taken
        return max(min(left, workingSet ?? left), leastContextMemory)
    }
}
