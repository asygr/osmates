import Foundation

// Why a paired Mac, the browser or a cloud client is not served.
public indirect enum RemoteFailure: Codable, Hashable, Sendable, Worded {
    case updating
    case sessionEnded
    case tooManyRegistrations
    case noRoomForClients
    case cloudClientsOff
    case tailnetPageNotServing
    case browserOffTurnOn
    case browserOff
    case browserUnreachable(TailnetProblem?)
    case cloudClientsNeedBrowser
    case listenersDidNotClose
    case localOff
    case networkOff
    case networkOffForPairing
    case keyRefused(String)
    case keyTooLate
    case deviceKey(DeviceKeyProblem)
    // The status, which says beside it how to go on.
    case notListening(DeviceKeyProblem)
    case noLongerPaired
    case noSignIn
    case noAnswer
    case unreachableNow
    case answerNotConfirmed
    case pairingUnanswered(address: String)
    case pairingNotUnderstood(address: String)
    case pairingEndedBeforeCode(host: String)
    case pairingNotKept
    case pairingNotSaved(FailureReason)
    case otherMac(OtherMacFailure, name: String)

    public func description(in words: Wording) -> String {
        switch self {
        case .updating:
            words("OSMates is being updated on this Mac")
        case .sessionEnded:
            words("the session ended")
        case .tooManyRegistrations:
            words("too many clients registered in the last minute: try again later")
        case .noRoomForClients:
            words("this Mac keeps no more cloud clients: revoke one first")
        case .cloudClientsOff:
            words("Cloud Clients are off on this Mac")
        case .tailnetPageNotServing:
            words("the tailnet page isn't serving, so no client can sign in")
        case .browserOffTurnOn:
            words("the browser at this Mac's tailnet name is off: turn it on first")
        case .browserOff:
            words("the browser at this Mac's tailnet name is off")
        case .browserUnreachable(nil):
            words("the browser at this Mac's tailnet name can't be reached: it isn't serving yet")
        case .browserUnreachable(let problem?):
            words("the browser at this Mac's tailnet name can't be reached: \(problem.reason(in: words))")
        case .cloudClientsNeedBrowser:
            words("cloud clients sign in on the tailnet page: turn the browser at the tailnet name on first")
        case .listenersDidNotClose:
            words(
                """
                Remote's listeners didn't close out the machine's network in time, so the machine doesn't start: \
                try again, or turn This Network and the browser at the tailnet name off
                """)
        case .localOff:
            words("Local is off on this Mac")
        case .networkOff:
            words("This Network is off on this Mac")
        case .networkOffForPairing:
            words("This Network is off: turn it on before you pair a Mac")
        case .keyRefused(let problem):
            words("the login keychain didn't take a new device key: \(problem)")
        case .keyTooLate:
            words("osmates-remoted didn't make a new device key in time")
        case .deviceKey(let problem):
            words("\(problem.reason(in: words)): see Settings > Remote")
        case .notListening(let problem):
            problem.reason(in: words)
        case .noLongerPaired:
            words("that Mac is no longer paired")
        case .noSignIn:
            words("the other Mac didn't sign the machine in")
        case .noAnswer:
            words("the other Mac didn't answer")
        case .unreachableNow:
            words("the other Mac can't be reached now")
        case .answerNotConfirmed:
            words("the other Mac didn't confirm the answer")
        case .pairingUnanswered(let address):
            words("\(address) closed the connection or didn't answer in time.")
        case .pairingNotUnderstood(let address):
            words("\(address) sent what the device protocol doesn't take.")
        case .pairingEndedBeforeCode(let host):
            words("The pairing ended before the code was typed on \(host).")
        case .pairingNotKept:
            words("The pairing wasn't kept.")
        case .pairingNotSaved(let reason):
            words("osmatesd didn't keep the pairing: \(words.reason(reason))")
        case .otherMac(let failure, let name):
            failure.description(of: name, in: words)
        }
    }
}
