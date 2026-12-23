import Foundation

// What a creation's machine installs, as its failures name it.
public enum InstalledPart: Codable, Hashable, Sendable {
    case macOS
    case windows
    case desktop
    case template
    case xcode
    case linux(LinuxInstaller)
}

// What a creation was doing when a person stopped its machine.
public enum StoppedInstallation: Codable, Hashable, Sendable {
    case macOS
    case macOSSetUp
    case xcode
    case windows
    case desktop
    case template
    case freeBSD
    case linux(LinuxInstaller)
}

// Why a creation ended without its machine.
public indirect enum CreationFailure: Codable, Hashable, Sendable, Worded {
    case noAccount(String)
    case installerStopped(String, hasLog: Bool)
    case desktopStopped(hasLog: Bool)
    case templateStopped(hasLog: Bool)
    case xcodeNotSetUp
    case macOSNotSetUp
    case macOSSetUpFailed(detail: FailureReason?)
    case firstLogon(WindowsFirstLogonStep)
    case firmwareDidNotStartSetup
    case noWindowsPassword
    case productKeyGone(String)
    case notInstalled(InstalledPart)
    case notInTime(InstalledPart)
    case macOSSetUpNotInTime
    case firstLogonNeverAnswered
    case stopped(StoppedInstallation)
    // The guest's own words.
    case desktopSaid(String)
    case templateSaid(String)
    case installerSaid(LinuxInstaller, String)
    case xcodeStepDidNotRun(XcodeSetUp.StepName, FailureReason)
    case xcodeStepFailed(XcodeSetUp.StepName, said: String)
    case xcodeNotMounted(within: Duration)
    case notSignedIn(user: String, within: Duration)

    public func description(in words: Wording) -> String {
        switch self {
        case .noAccount(let name):
            words("\(name)'s restore image provides no account.")
        case .installerStopped(let title, hasLog: true):
            words("\(title) stopped before its installation finished; the console log says how far.")
        case .installerStopped(let title, hasLog: false):
            words("\(title) stopped before its installation finished.")
        case .desktopStopped(hasLog: true):
            words("The desktop's set-up stopped before it finished; the console log has what it printed.")
        case .desktopStopped(hasLog: false):
            words("The desktop's set-up stopped before it finished.")
        case .templateStopped(hasLog: true):
            words("The template's set-up stopped before it finished; the console log has what it printed.")
        case .templateStopped(hasLog: false):
            words("The template's set-up stopped before it finished.")
        case .xcodeNotSetUp:
            words("macOS stopped before Xcode was set up.")
        case .macOSNotSetUp:
            words("macOS stopped before its set-up finished.")
        case .macOSSetUpFailed(let detail?):
            words("macOS could not be set up: \(words.reason(detail))")
        case .macOSSetUpFailed(nil):
            words("macOS could not be set up: its machine failed.")
        case .firstLogon(let step):
            step.failure(in: words)
        case .firmwareDidNotStartSetup:
            words("The firmware did not start Windows Setup.")
        case .noWindowsPassword:
            words("A Windows machine needs a password for its account.")
        case .productKeyGone(let name):
            words("The product key of \(name) is no longer in the Keychain.")
        case .notInstalled(let part):
            Self.notInstalled(part, in: words)
        case .notInTime(let part):
            Self.notInTime(part, in: words)
        case .macOSSetUpNotInTime:
            words("macOS was not set up in time.")
        case .firstLogonNeverAnswered:
            words("Windows was not installed in time: the guest agent its first logon installs never answered.")
        case .stopped(let installation):
            Self.stopped(installation, in: words)
        case .desktopSaid, .templateSaid, .installerSaid, .xcodeStepDidNotRun, .xcodeStepFailed:
            text(in: words).description
        case .xcodeNotMounted(let limit):
            words("The guest did not mount Xcode's share within \(words.duration(limit)).")
        case .notSignedIn(let user, let limit):
            words("macOS did not sign \(user) in by itself within \(words.duration(limit)).")
        }
    }

    // The sentences that quote the guest keep its words apart.
    public func text(in words: Wording) -> HostText {
        switch self {
        case .desktopSaid(let said):
            words.text("The desktop's set-up said \(words.guest(said)); the console log has what it printed.")
        case .templateSaid(let said):
            words.text("The template's set-up said \(words.guest(said)); the console log has what it printed.")
        case .installerSaid(let installer, let said):
            words.text(
                "\(installer.title)'s installation said \(words.guest(said)); the console log has what it printed.")
        case .xcodeStepDidNotRun(let step, let reason):
            words.text("\(step.description(in: words)) did not run: \(words.reason(reason))")
        case .xcodeStepFailed(let step, let said):
            words.text("\(step.description(in: words)) failed: \(words.guest(said))")
        default:
            HostText(host: description(in: words))
        }
    }

    private static func notInstalled(_ part: InstalledPart, in words: Wording) -> String {
        switch part {
        case .macOS: words("macOS was not installed.")
        case .windows: words("Windows was not installed.")
        case .desktop: words("The desktop was not installed.")
        case .template: words("The template was not installed.")
        case .xcode: words("Xcode was not installed.")
        case .linux(let installer): words("\(installer.title) was not installed.")
        }
    }

    private static func notInTime(_ part: InstalledPart, in words: Wording) -> String {
        switch part {
        case .macOS: words("macOS was not installed in time.")
        case .windows: words("Windows was not installed in time.")
        case .desktop: words("The desktop was not installed in time.")
        case .template: words("The template was not installed in time.")
        case .xcode: words("Xcode was not installed in time.")
        case .linux(let installer): words("\(installer.title) was not installed in time.")
        }
    }

    private static func stopped(_ installation: StoppedInstallation, in words: Wording) -> String {
        switch installation {
        case .macOS: words("macOS was stopped before its installation finished.")
        case .macOSSetUp: words("macOS was stopped before its set-up finished.")
        case .xcode: words("macOS was stopped before Xcode was set up.")
        case .windows: words("Windows was stopped before Setup finished.")
        case .desktop: words("The desktop's set-up was stopped before it finished.")
        case .template: words("The template's set-up was stopped before it finished.")
        case .freeBSD: words("FreeBSD was stopped before its creation finished.")
        case .linux(let installer): words("\(installer.title) was stopped before its installation finished.")
        }
    }
}
