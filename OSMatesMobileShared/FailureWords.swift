import Foundation
import OSMatesMobileDomain
import OSMatesMobilePresentation

extension MacProblem {
    // The app's own words for a refusal it knows. For any other the Mac's, all of them.
    var text: String {
        switch code {
        case Self.noSuchMachine: String(localized: "This machine isn’t on your Mac anymore.")
        case Self.noSuchRecording: String(localized: "This recording isn’t on your Mac anymore.")
        case Self.noSuchMedia: String(localized: "Your Mac doesn’t have this picture or video anymore.")
        case Self.noSuchOperation: String(localized: "Update OSMates on your Mac to see this.")
        case Self.keyInUse: String(localized: "Another device uses these keys. Remove it on your Mac, then try again.")
        case Self.notAnIPhone: String(localized: "Your Mac knows this device as something other than an iPhone.")
        case Self.serviceUnavailable: String(localized: "Your Mac can’t answer this now. Try again in a minute.")
        default: ([title, detail].compactMap(\.self) + fields.map(\.detail)).joined(separator: "\n")
        }
    }
}

@MainActor extension MacFailure {
    func text(mac: String) -> String {
        if case .refused(let problem) = self { return problem.text }
        if isWithoutAnswer {
            return String(localized: "“\(mac)” didn’t answer.")
        }
        return String(localized: "“\(mac)” can’t be used now.")
    }
}

@MainActor extension AnswerFailure {
    func text(mac: String) -> String {
        switch self {
        case .notSent: String(localized: "“\(mac)” didn’t get your answer. Check the connection, then answer again.")
        case .gone: String(localized: "This question isn’t on “\(mac)” anymore.")
        case .refused(let failure): failure.text(mac: mac)
        }
    }
}

@MainActor extension MacNotice {
    // For a line under the Mac's name.
    var shortText: String {
        switch self {
        case .noNetwork: String(localized: "No network")
        case .localNetworkOff: String(localized: "Local Network is off")
        case .vpnNeeded, .unreachable, .otherComputer, .refused: String(localized: "Can’t be reached")
        case .removed: String(localized: "Removed this \(Device.name)")
        case .maybeRemoved: String(localized: "May have removed this \(Device.name)")
        case .updateMac: String(localized: "Needs an update of OSMates")
        case .updateApp: String(localized: "This app needs an update")
        case .keysGone, .keysUnavailable: String(localized: "Can’t use this \(Device.name)’s keys")
        }
    }
}
