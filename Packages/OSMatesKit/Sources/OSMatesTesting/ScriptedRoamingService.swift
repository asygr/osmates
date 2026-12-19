import Foundation
import OSMatesApplication
import OSMatesDomain
import Synchronization

// osmatesd's roaming as a test scripts it: each request answers what was scripted for it, in order, the last answer
// staying until another is scripted, and `.done` when nothing was. It keeps every request it got.
public final class ScriptedRoamingService: RoamingService {
    private struct State {
        var answers: [RoamingRequest: [Result<RoamingReply, any Error>]] = [:]
        // Requests whose last answer was given, which the next scripted one replaces.
        var given: Set<RoamingRequest> = []
        var requests: [RoamingRequest] = []

        mutating func script(_ request: RoamingRequest, _ answer: Result<RoamingReply, any Error>) {
            if given.remove(request) != nil {
                answers[request] = []
            }
            answers[request, default: []].append(answer)
        }
    }

    private let state = Mutex(State())

    public init() {}

    public var requests: [RoamingRequest] {
        state.withLock { $0.requests }
    }

    public func answer(_ request: RoamingRequest, with reply: RoamingReply) {
        state.withLock { $0.script(request, .success(reply)) }
    }

    public func fail(_ request: RoamingRequest, with error: any Error) {
        state.withLock { $0.script(request, .failure(error)) }
    }

    public func roaming(_ request: RoamingRequest) async throws -> RoamingReply {
        let answer = state.withLock { state -> Result<RoamingReply, any Error> in
            state.requests.append(request)
            guard var answers = state.answers[request], let first = answers.first else { return .success(.done) }
            if answers.count > 1 {
                answers.removeFirst()
                state.answers[request] = answers
            } else {
                state.given.insert(request)
            }
            return first
        }
        return try answer.get()
    }
}
