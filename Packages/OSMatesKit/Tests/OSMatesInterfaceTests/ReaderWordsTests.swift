import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesPresentation
import OSMatesTesting
import Testing

@testable import OSMatesInterface

// ADR-0275: a cause the interface shows is worded for the person who reads. A sentence left in English has no mark.
@MainActor @Suite struct ReaderWordsTests {
    nonisolated static let words: Wording = {
        let catalog = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "../../Sources/OSMatesInterface/Resources/Localizable.xcstrings").standardizedFileURL
        do { return try ReaderWording.marked(catalog: catalog) } catch { fatalError("\(catalog.path): \(error)") }
    }()

    private func expectMarked(
        _ shown: String?, _ what: Comment, sourceLocation: SourceLocation = #_sourceLocation
    ) {
        #expect(
            shown.map(ReaderWording.isMarked) == true, "\(what): \(shown ?? "nothing")", sourceLocation: sourceLocation)
    }

    @Test func eachWordsFunctionWordsItsCause() {
        let words = Self.words
        let silent = Explanation(ServiceError.serviceUnreachable("it was invalidated"))
        expectMarked(BackgroundServiceWords.description(.notResponding(silent), in: words), "not responding")
        expectMarked(BackgroundServiceWords.description(.didNotStart(.readOnlyVolume), in: words), "not started")
        expectMarked(ClipboardWords.channel(.unavailable(.noClipboard(.machinePaused(.person))), in: words), "channel")
        expectMarked(ClipboardWords.channel(.failed(.clipboard(.filesNotListed)), in: words), "failed carry")
        expectMarked(ClipboardWords.leftOut(ClipboardLeftOut(.files, .filesNotListed), in: words), "left out")
        expectMarked(
            CreatorWords.problem(
                ImageRepositoryProblem(repository: "ghcr.io/a/b", problem: .machine(.didNotStop("dev"))), in: words),
            "image repository")
        expectMarked(
            CreatorWords.problem(MachineRequestProblem(.userData, .userDataCompression(.moreMembers)), in: words),
            "gzip")
        expectMarked(OverviewWords.kept(because: .machine(.agentDidNotAnswer("dev", .seconds(10))), in: words), "kept")
        expectMarked(
            OverviewWords.agent(
                GuestAgentStatus(
                    identity: FakeGuestAgent.identity(),
                    problem: .guestAgent(.notAnsweredYet)), in: words), "guest agent")
        expectMarked(
            MachineSettingsWords.forwardState(
                ForwardStatus(
                    forward: PortForward(hostPort: 8080, guestPort: 80), state: .unavailable(.forwarding(.notBoundYet))),
                in: words), "forward")
        for part in IsolationPart.allCases {
            let left = IsolationLeftOn([IsolationReport.Failure(part: part, reason: .machine(.didNotStop("dev")))])
            expectMarked(Explanation(left).explanation(in: words).description, "isolation, \(part)")
        }
        for failure in [
            RemoteFailure.pairingUnanswered(address: "studio.local"), .pairingNotUnderstood(address: "studio.local"),
            .pairingEndedBeforeCode(host: "Studio"), .pairingNotKept, .pairingNotSaved(.machine(.didNotStop("dev"))),
        ] {
            expectMarked(failure.description(in: words), "\(failure)")
        }
        for hold in [GuestHold.paused(.person), .takingSnapshot, .savingToSuspend] {
            expectMarked(hold.description(in: words), "\(hold)")
        }
        for end in [
            MachineEnd.installationNotTaken(byBuild: "0.8.0"), .installationNotTakenBack(within: .seconds(5)),
            .guestStayedOn(after: .seconds(90)),
        ] {
            expectMarked(end.description(in: words), "\(end)")
        }
        expectMarked(
            OpenedFileProblem.notBootableISO(.x86Only).explanation(file: "a.iso").explanation(in: words).description,
            "opened file")
        expectMarked(USBWords.refusal(.notOnThisEngine, in: words), "USB refusal")
        expectMarked(
            UpdateWords.message(
                of: .failed(.update(.anotherFinish(process: 42))), installed: nil, running: nil, in: words), "update")
    }

    // Each sample's sentence is in the catalog, and none is left in English.
    @Test(arguments: ServiceErrorSamples.all.filter(isForThePerson)) func everyServiceErrorIsWorded(
        _ error: ServiceError
    ) {
        expectMarked(error.explanation(in: Self.words).problem.description, "\(error)")
    }

    // An agent's own refusals stay English, and so does the end of a process only it or `osmates` follows.
    nonisolated private static func isForThePerson(_ error: ServiceError) -> Bool {
        if case .guestProcessLost = error { return false }
        return !ServiceErrorSamples.isAgentSessionOnly(error)
    }
}
