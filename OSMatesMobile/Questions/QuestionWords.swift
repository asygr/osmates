import Foundation
import OSMatesMobileDevice
import OSMatesMobileDomain
import OSMatesMobilePresentation

@MainActor extension QuestionsModel.Status {
    // For a line in the list.
    var shortText: String {
        switch self {
        case .waiting: ""
        case .sending: String(localized: "Sending your answer…")
        case .sent: String(localized: "Sent, waiting for your Mac")
        case .unconfirmed: String(localized: "Your Mac didn’t say whether your answer came in time")
        case .timeUp: String(localized: "The time to answer is up")
        case .gone: String(localized: "Not on your Mac anymore")
        case .ended(let closing): closing.shortText
        }
    }

    var symbol: String {
        switch self {
        case .waiting: "questionmark.bubble"
        case .sending, .sent: "paperplane"
        case .unconfirmed: "questionmark.circle"
        case .timeUp: "clock.badge.questionmark"
        case .gone: "questionmark.square.dashed"
        case .ended(let closing):
            switch closing.reason {
            case .allowed: "checkmark.circle"
            case .denied: "nosign"
            case .expired: "clock.badge.xmark"
            case .withdrawn, .replaced, .other: "arrow.uturn.backward.circle"
            }
        }
    }

    // Under the line, for what the line leaves open.
    func detail(mac: String) -> String? {
        switch self {
        case .sent:
            String(localized: "“\(mac)” can’t be reached now. It gets your answer from iCloud.")
        case .unconfirmed: String(localized: "To see how the question ended, look at “\(mac)”.")
        case .timeUp: String(localized: "“\(mac)” hasn’t said yet how the question ended.")
        case .gone: String(localized: "The agent may have asked again in other words.")
        case .ended(let closing):
            switch closing.reason {
            case .expired: String(localized: "The agent got no permission. It can ask again.")
            case .replaced: String(localized: "The agent asked again. Answer the newer question.")
            default: nil
            }
        case .waiting, .sending: nil
        }
    }
}

extension QuestionClosing {
    @MainActor fileprivate var shortText: String {
        let time = at.shortMoment
        return switch (reason, by) {
        case (.allowed, .thisDevice): String(localized: "Allowed on this \(Device.name) at \(time)")
        case (.allowed, .otherDevice): String(localized: "Allowed on another device at \(time)")
        case (.allowed, .mac): String(localized: "Allowed on your Mac at \(time)")
        case (.denied, .thisDevice): String(localized: "Not allowed on this \(Device.name) at \(time)")
        case (.denied, .otherDevice): String(localized: "Not allowed on another device at \(time)")
        case (.denied, .mac): String(localized: "Not allowed on your Mac at \(time)")
        case (.expired, _): String(localized: "Nobody answered in time")
        case (.withdrawn, _): String(localized: "The agent doesn’t need it anymore")
        case (.replaced, _): String(localized: "Replaced by a newer question")
        case (.other, _): String(localized: "Closed on your Mac at \(time)")
        }
    }
}

extension Asker {
    // How sure the Mac is of the name over it.
    var identityText: String? {
        switch identity {
        case .signed(let signer?): String(localized: "Signed by \(signer)")
        case .signed(nil): String(localized: "Signed by its developer")
        case .apple: String(localized: "Signed by Apple")
        case .adHoc, .unsigned: String(localized: "Not signed, so the name isn’t proven")
        case .unidentified: String(localized: "Your Mac can’t tell which program this is")
        case .guest: String(localized: "Runs in a virtual machine")
        case .remote: String(localized: "Runs on another computer")
        case .unknown: nil
        }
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

extension DeviceOwner.Proof {
    // Under Allow: what comes after the tap.
    var text: String {
        switch self {
        case .faceID: String(localized: "Allow asks for Face ID.")
        case .touchID: String(localized: "Allow asks for Touch ID.")
        case .opticID: String(localized: "Allow asks for Optic ID.")
        case .passcode: String(localized: "Allow asks for your passcode.")
        }
    }
}
