import Foundation
import OSMatesTesting
import Testing

@Suite(.timeLimit(.minutes(1))) struct ExitTestParentTests {
    @Test func aChildThatWouldStartChildrenEndsItself() async throws {
        ExitTestParent.claim()
        let result = try #require(
            await #expect(processExitsWith: .exitCode(EX_SOFTWARE), observing: [\.standardErrorContent]) {
                ExitTestParent.claim()
            })
        let errors = String(decoding: result.standardErrorContent, as: UTF8.self)
        #expect(errors.contains("this child of \(getpid()) runs the suite"))
    }
}
