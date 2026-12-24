import Foundation

// Why another Mac isn't reached, doesn't pair or doesn't do what this one asks of it (ADR-0279).
public enum OtherMacFailure: Codable, Hashable, Sendable {
    case noNetwork
    case unreachable
    case localNetworkDenied
    case otherComputer
    case endedConnection
    case notKnownThere
    case tooNew
    case tooOld
    case cannotConfirm
    case keysNotWorking
    // The other Mac's own words.
    case refused(String)
    case pairingRefused
    case pairingExpired
    case pairingClosed
    case pairingBusy
    case otherDigits
    case pairingNotSaved
    case notAnAddress
    case codeOutOfDate

    func description(of mac: String, in words: Wording) -> String {
        switch self {
        case .noNetwork: words("this Mac has no network")
        case .unreachable: words("\(mac) didn't answer")
        case .localNetworkDenied:
            words("macOS keeps OSMates from the local network: see System Settings > Privacy & Security")
        case .otherComputer: words("another computer answers at \(mac)'s address")
        case .endedConnection: words("\(mac) ended the connection")
        case .notKnownThere: words("\(mac) no longer knows this Mac: pair the two again")
        case .tooNew: words("\(mac) has a newer OSMates: update this Mac's")
        case .tooOld: words("\(mac) has an older OSMates: update it there")
        case .cannotConfirm: words("\(mac) needs a confirmation this Mac can't give")
        case .keysNotWorking: words("this Mac's keys don't work")
        case .refused(let answer): answer
        case .pairingRefused: words("the other Mac chose Don't Allow")
        case .pairingExpired: words("the pairing ended before the other Mac answered")
        case .pairingClosed: words("pairing isn't open there: choose Pair a Mac on it, in Settings > Remote")
        case .pairingBusy: words("it is pairing with another device: try again in a moment")
        case .otherDigits: words("the numbers were not the same")
        case .pairingNotSaved: words("OSMates couldn't keep the pairing")
        case .notAnAddress: words("that isn't a name or an address")
        case .codeOutOfDate: words("the code doesn't work any more")
        }
    }
}
