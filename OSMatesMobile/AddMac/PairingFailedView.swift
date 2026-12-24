import OSMatesMobileDomain
import OSMatesMobilePresentation
import SwiftUI
import UIKit

// The device's name is the main actor's, and an error isn't by default.
@MainActor extension PairingFailure {
    func title(mac: String?) -> String {
        switch self {
        case .notAPairingCode: String(localized: "This Isn’t an OSMates Code")
        case .notAnAddress: String(localized: "This Isn’t an Address")
        case .closed: String(localized: "Your Mac Isn’t Waiting for a Device")
        case .busy: String(localized: "Your Mac Is Busy")
        case .codeOutOfDate, .expired: String(localized: "The Code Expired")
        case .refused:
            mac.map { String(localized: "“\($0)” Didn’t Allow This Device") }
                ?? String(localized: "Your Mac Didn’t Allow This Device")
        case .otherDigits: String(localized: "Pairing Stopped")
        case .notSaved: String(localized: "This Mac Can’t Be Saved")
        case .mac(let failure): failure.pairingTitle(mac: mac)
        }
    }

    var text: String {
        switch self {
        case .notAPairingCode:
            String(localized: "Scan the code that OSMates shows on your Mac in Settings > Remote.")
        case .notAnAddress:
            String(localized: "Enter a name such as mac-studio.local, or an IP address such as 192.168.1.20.")
        case .closed, .codeOutOfDate, .expired:
            String(localized: "On your Mac, open OSMates > Settings > Remote, then click Add iPhone or iPad again.")
        case .busy: String(localized: "Another device is asking, or this one asked too often. Try again in a minute.")
        case .refused: String(localized: "Someone clicked Don’t Allow on the Mac.")
        case .otherDigits:
            String(
                localized:
                    "Different numbers can mean that another device answered. Scan the code on your Mac instead.")
        case .notSaved: String(localized: "Free up some space on this \(Device.name), then try again.")
        case .mac(let failure): failure.pairingText
        }
    }
}

@MainActor extension MacFailure {
    fileprivate func pairingTitle(mac: String?) -> String {
        switch self {
        case .localNetworkDenied: String(localized: "Local Network Is Off")
        case .noNetwork: String(localized: "No Network")
        case .macTooOld: String(localized: "Update OSMates on Your Mac")
        case .appTooOld: String(localized: "Update OSMates on This \(Device.name)")
        case .keys, .cannotConfirm: String(localized: "This \(Device.name)’s Keys Can’t Be Used")
        case .refused(let problem): problem.title
        case .unreachable, .otherComputer, .endedAfterKey, .maybeRemoved, .removed:
            mac.map { String(localized: "Can’t Reach “\($0)”") } ?? String(localized: "Can’t Reach Your Mac")
        }
    }

    fileprivate var pairingText: String {
        switch self {
        case .localNetworkDenied: String(localized: "OSMates needs it to reach your Mac at home.")
        case .noNetwork: String(localized: "Connect this \(Device.name) to a network, then try again.")
        case .macTooOld: String(localized: "Its version doesn’t work with this app.")
        case .appTooOld: String(localized: "Your Mac has a newer version than this app knows.")
        case .keys(.lost):
            String(localized: "Your Macs know keys that are gone. Remove your Macs in Settings, then add them again.")
        case .keys, .cannotConfirm: String(localized: "Restart this \(Device.name), then try again.")
        case .refused(let problem): problem.detail ?? String(localized: "Try again in a minute.")
        case .otherComputer:
            String(localized: "Another computer answered at its address. Show a new code on your Mac and scan that.")
        case .unreachable, .endedAfterKey, .maybeRemoved, .removed:
            String(
                localized:
                    "Check that your Mac is awake, that OSMates has Remote turned on, and that both are on the same network or VPN."
            )
        }
    }
}

struct PairingFailedView: View {
    let failure: PairingFailure
    let macName: String?
    let model: AddMacModel
    @Environment(\.openURL) private var openURL

    var body: some View {
        ContentUnavailableView {
            Label {
                Text(verbatim: failure.title(mac: macName))
            } icon: {
                Image(systemName: failure == .mac(.localNetworkDenied) ? "network.slash" : "exclamationmark.triangle")
            }
        } description: {
            Text(verbatim: failure.text)
        } actions: {
            Group {
                switch failure {
                case .mac(.localNetworkDenied):
                    Button("Open Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                    .buttonStyle(.borderedProminent)
                    Button("Try Again") { model.tryAgain() }
                case .otherDigits, .mac(.otherComputer):
                    Button("Scan Code") { model.startOver(at: [.code]) }.buttonStyle(.borderedProminent)
                    if model.canRepeat { Button("Try Again") { model.tryAgain() } }
                    addressInstead
                default:
                    Button(model.needsNewCode ? "Scan Code" : "Try Again") { model.tryAgain() }
                        .buttonStyle(.borderedProminent)
                    addressInstead
                }
            }
            .pageActions()
        }
        .navigationTitle("Add a Mac")
    }

    @ViewBuilder private var addressInstead: some View {
        if model.entries == [.code] {
            Button("Enter Address Instead") { model.startOver(at: [.address]) }
        }
    }
}
