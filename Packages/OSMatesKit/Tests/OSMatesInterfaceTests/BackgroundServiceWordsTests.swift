import AppKit
import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesPresentation
import Testing

@testable import OSMatesInterface

// ADR-0232: the library, Settings > General and the welcome word the background service once.
@Suite struct BackgroundServiceWordsTests {
    static let silent = Explanation(
        problem: "The connection to osmatesd was interrupted.", suggestion: "Try again, or restart this Mac.")
    static let states: [BackgroundServiceState] = [
        .running, .off, .waitingForApproval, .didNotStart(.failed("The operation couldn’t be completed.")),
        .didNotStart(.alreadyRegistered), .missingFromApp, .notResponding(silent),
    ]

    @Test func eachProblemHasItsOwnTitleWordsAndNextStep() {
        let problems = Self.states.dropFirst()
        #expect(Set(problems.map { BackgroundServiceWords.description($0) }).count == problems.count)
        for state in problems {
            #expect(!BackgroundServiceWords.title(state).isEmpty && !state.actions.isEmpty, "\(state)")
        }
        let failed = BackgroundServiceState.didNotStart(.failed("The operation couldn’t be completed."))
        #expect(BackgroundServiceWords.description(failed) == "The operation couldn’t be completed.", "macOS's reason")
        #expect(BackgroundServiceWords.description(.notResponding(Self.silent)) == Self.silent.description)
    }

    @Test func eachSymbolIsTheSystems() {
        for state in Self.states {
            let symbol = BackgroundServiceWords.symbolName(state)
            #expect(NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil, "\(symbol)")
        }
    }

    // A button opens another window or app, or asks before it acts, only with an ellipsis.
    @Test func onlyButtonsThatOpenOrAskEndInAnEllipsis() {
        let opening: Set<BackgroundServiceAction> = [.openLoginItems, .openDownloadPage, .collectDiagnostics]
        for action in BackgroundServiceAction.allCases {
            #expect(BackgroundServiceWords.title(of: action).hasSuffix("…") == opening.contains(action), "\(action)")
        }
    }
}
