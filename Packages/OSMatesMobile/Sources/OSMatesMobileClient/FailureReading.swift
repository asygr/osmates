import Foundation
import OSMatesMobileDomain
import OSMatesRemoteAPI
import OSMatesRemoteProtocol

extension MacProblem {
    init(_ problem: Components.Schemas.Problem) {
        self.init(
            code: problem.code.text, title: problem.title, detail: problem.detail,
            fields: (problem.errors ?? []).map { Field(pointer: $0.pointer, detail: $0.detail) },
            fingerprints: problem.fingerprints ?? [])
    }

    // Nil for a code of a newer Mac.
    public var known: Components.Schemas.ProblemCode.Known? { .init(rawValue: code) }
}

extension MacFailure {
    init(_ failure: RemoteFailure, on session: PinnedSession? = nil) {
        switch failure {
        case .refused(let problem, _):
            switch problem.code.known {
            case .deviceNotPaired: self = .removed
            case .clientTooOld: self = .appTooOld
            // No key was there to sign with, or the Mac doesn't know it.
            case .confirmationRequired, .confirmationInvalid: self = .cannotConfirm
            default: self = .refused(MacProblem(problem))
            }
        case .failed(_, let error as MacFailure): self = error
        case .failed(_, let error as KeyFailure): self = .keys(error)
        case .failed(_, _ as ConfirmationError): self = .cannotConfirm
        case .failed(_, let error as URLError): self.init(error, on: session)
        case .failed: self = .unreachable
        }
    }

    private init(_ error: URLError, on session: PinnedSession?) {
        if session?.sawOtherKey == true {
            self = .otherComputer
            return
        }
        switch error.code {
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff: self = .noNetwork
        case .networkConnectionLost, .secureConnectionFailed, .clientCertificateRejected, .clientCertificateRequired:
            self = session?.macKey == nil ? .unreachable : .endedAfterKey
        default: self = .unreachable
        }
    }

    // Which of several addresses says most about the Mac.
    var weight: Int {
        switch self {
        case .removed: 9
        case .refused, .keys, .cannotConfirm: 8
        case .macTooOld, .appTooOld: 7
        case .endedAfterKey, .maybeRemoved: 6
        case .localNetworkDenied: 5
        case .otherComputer: 4
        case .unreachable: 3
        case .noNetwork: 2
        }
    }
}
