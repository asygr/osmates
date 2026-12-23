import Foundation
import OSMatesApplication
import OSMatesDomain

// Windows' shut-down can wait out its servicing (ADR-0060), so the wait for the run's end is minutes long. A guest that
// declines ends it, with the machine's window in front, where the guest may ask about unsaved work.
enum CompactionAfterShutDown {
    static func start(
        of machine: String, named name: String, service: any VirtualMachineService, jobs: any JobService,
        waiting wait: Duration, every retry: Duration
    ) async throws -> JobStatus {
        let deadline = ContinuousClock.now + wait
        while true {
            let info = try await service.info(of: machine)
            if info.status.state.isFinal { break }
            let declined = info.status.shutDownRequest == .unanswered
            if declined, info.status.display != nil {
                try? await service.showWindow(of: info.status.id)
            }
            guard !declined, ContinuousClock.now < deadline else {
                throw ServiceError.compactingRunningMachine(name)
            }
            try await Task.sleep(for: retry)
        }
        return try await jobs.startJob(.compactDisk(machine: machine), media: nil)
    }
}
