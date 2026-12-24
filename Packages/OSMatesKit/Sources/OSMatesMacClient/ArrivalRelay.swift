import Foundation
import OSMatesDomain
import OSMatesMobileClient
import OSMatesMobileDomain
import OSMatesRemoteAPI
import OSMatesRemoteProtocol

extension MacRelay {
    // One question of a move, on a connection of its own: osmatesd asks again after a cut and after a restart.
    public func ask(_ ask: ArrivalAsk, of mac: OSMatesMobileDomain.PairedMac) async throws(MacFailure) -> ArrivalAnswer
    {
        let reached = try await ReachedMac.reach(mac, with: identity, agent: agent)
        defer { reached.close() }
        do {
            return try await RemoteFailure.catching {
                switch ask {
                case .isOpen:
                    let mac = try await reached.client.getMac().ok.body.json
                    return mac.capabilities.contains { $0.known == .receiveMachines } ? .open : .closed
                case .take(let arrival, let key):
                    let job = try await reached.client.receiveMachine(
                        headers: .init(idempotencyKey: key.uuidString.lowercased()),
                        body: .json(
                            .init(machineId: arrival.machine, storeId: arrival.store, volumeId: arrival.volume))
                    ).accepted.body.json
                    return .job(job.id)
                case .job(let id, let wait):
                    return ArrivalAnswer(
                        try await reached.client.getJob(
                            path: .init(jobId: id), query: .init(wait: Int(wait.components.seconds))
                        ).ok.body.json)
                }
            }
        } catch {
            guard let problem = error.problem else { throw await reached.failure(error) }
            if problem.code.known == .noSuchJob { return .forgotten }
            // No answer to the question: osmatesd tries again.
            if problem.code.known == .deviceNotPaired { throw .removed }
            return .failed(Explanation(problem))
        }
    }
}

extension ArrivalAnswer {
    init(_ job: Components.Schemas.Job) {
        switch job.state.known {
        case .succeeded: self = .taken
        case .failed: self = .failed(job.problem.map(Explanation.init) ?? Explanation(problem: job.title))
        case .cancelled: self = .failed(Explanation(problem: "The other Mac stopped taking the machine."))
        case .running, nil:
            self = .running(JobProgress(fraction: job.fraction, message: HostText(host: job.title)))
        }
    }
}

extension Explanation {
    // The other Mac's words are its own app's, not a guest's.
    init(_ problem: Components.Schemas.Problem) {
        self.init(
            code: problem.code.text, problem: problem.title, suggestion: problem.detail,
            kind: problem.kind?.value1.flatMap { ProblemKind(rawValue: $0.rawValue) } ?? .failed)
    }
}
