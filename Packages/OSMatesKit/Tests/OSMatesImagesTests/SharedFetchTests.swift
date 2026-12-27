import Foundation
import OSMatesDomain
import Testing

@testable import OSMatesImages

struct SharedFetchTests {
    @Test(arguments: [true, false])
    func aFetchThatEndedTakesNoNewCaller(fails: Bool) async throws {
        let fetch = SharedFetch()
        let caller = try #require(fetch.join { _ in })
        fetch.start { _ in
            if fails { throw CocoaError(.fileReadUnknown) }
        }
        if fails {
            await #expect(throws: CocoaError.self) { try await fetch.wait(caller) }
        } else {
            try await fetch.wait(caller)
        }
        #expect(fetch.isEnding)
        #expect(fetch.join { _ in } == nil)
    }

    @Test func aCallerThatJoinedBeforeTheEndGetsTheOutcome() async throws {
        let fetch = SharedFetch()
        let first = try #require(fetch.join { _ in })
        let second = try #require(fetch.join { _ in })
        fetch.start { _ in }
        try await fetch.wait(first)
        await fetch.ended()
        try await fetch.wait(second)
    }
}
