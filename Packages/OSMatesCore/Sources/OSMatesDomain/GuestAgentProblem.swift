import Foundation

// Why a machine's guest agent did not answer, or is not used. What the guest says of itself stays its own piece
// (ADR-0102).
public indirect enum GuestAgentProblem: Codable, Hashable, Sendable {
    case machineOff
    case machinePaused(PauseReason)
    case updating(from: GuestAgentIdentity, to: String)
    case installingDrivers(String)
    case installingGraphicsDriver(String)
    case removingGraphicsDriver
    case notAnsweredYet
    case connectionClosed
    case notUpdated(GuestAgentIdentity, to: String, reason: String)
    case otherSystem(GuestOperatingSystem, machine: GuestOperatingSystem)
    case noneForSystem(GuestOperatingSystem)
    case otherArchitecture(String, app: String)
    case otherProtocol(GuestAgentIdentity)
    // What a request that waited for the agent met, with how long the guest is silent.
    case nothingAnswered(GuestSilence)
    case nothingAnsweredWithin(Duration, FailureReason?, GuestSilence)
    case notAnsweredAgain(GuestSilence)
    case busy(GuestAgentProblem, GuestSilence)
    case silent(FailureReason, GuestSilence)

    public func text(in words: Wording) -> HostText {
        switch self {
        case .machineOff: words.text("The machine is off.")
        case .machinePaused(let reason): words.text("The machine is paused: \(reason.description(in: words)).")
        case .updating(let from, let to):
            words.text("The guest agent is being updated from \(from.text.quoted) to \(to).")
        case .installingDrivers(let set): words.text("The guest agent is installing Windows drivers \(set).")
        case .installingGraphicsDriver(let name):
            words.text("The guest agent is installing the Windows 3D driver \(name).")
        case .removingGraphicsDriver: words.text("The guest agent is removing the Windows 3D driver.")
        case .notAnsweredYet: words.text("The guest agent has not answered yet.")
        case .connectionClosed: words.text("The connection to the guest agent closed.")
        case .notUpdated(let identity, let build, let reason):
            words.text(
                """
                The guest agent \(identity.text.quoted) could not be updated to the app's \(build), so it serves no \
                requests: \(words.guest(reason.clause)). Starting the machine again tries again.
                """)
        case .otherSystem(let agent, let machine):
            words.text(
                "The guest agent says it runs in \(agent.rawValue), but the machine runs \(machine.rawValue).")
        case .noneForSystem(let system): words.text("The app has no guest agent for \(system.rawValue).")
        case .otherArchitecture(let guest, let app):
            words.text("The guest agent runs on \(words.guest(guest)), but the app's runs on \(app).")
        case .otherProtocol(let identity):
            words.text(
                "The guest agent \(identity.text.quoted) is the app's build, but does not speak its protocol.")
        case .nothingAnswered(let silence):
            Self.sentences(
                [words.text("Nothing answered in the guest."), silence.text(in: words)]
                    + (silence.answeredSinceStart ? [] : [Self.whereTheAgentComesFrom(in: words)]))
        case .nothingAnsweredWithin(let wait, let reason, let silence):
            Self.sentences(
                [
                    words.text("Nothing answered in the guest within \(words.duration(wait))."),
                    Self.whereTheAgentComesFrom(in: words),
                ] + (reason.map { [words.text("(\(words.reason($0)))")] } ?? []) + [silence.text(in: words)])
        case .notAnsweredAgain(let silence):
            Self.sentences([
                words.text("The connection to the guest agent closed, and it has not answered again."),
                silence.text(in: words),
            ])
        case .busy(let problem, let silence):
            Self.sentences([
                words.text("\(problem.text(in: words).clause.quoted); try again in a moment."), silence.text(in: words),
            ])
        case .silent(let reason, let silence):
            Self.sentences([reason.text(in: words), silence.text(in: words)])
        }
    }

    public static func whereTheAgentComesFrom(in words: Wording) -> HostText {
        words.text(
            """
            Linux and Windows machines from the library run the agent once they have booted; a macOS guest needs \
            OSMates Agent.pkg from \(MacGuestTools.mountPoint) installed once where its IPSW or the Mac was older than \
            macOS 27.
            """)
    }

    private static func sentences(_ sentences: [HostText]) -> HostText {
        sentences.joined(separator: " ")
    }
}
