import Testing

@testable import OSMatesDomain

// Why a view shows no picture (ADR-0174).
@Suite struct RemoteViewTests {
    @Test func reasonsHaveOneCodeEachAndOnlyTheGuestsComeFromTheGuest() {
        let codes = RemoteViewReason.allCases.map(\.code)
        #expect(Set(codes).count == codes.count)
        #expect(RemoteViewReason.allCases.allSatisfy { RemoteViewReason(code: $0.code) == $0 })
        #expect(
            RemoteViewReason.allCases.filter { !$0.isGuests } == [
                .notRunning, .tooManyViews, .agentNotUp, .agentTooOld, .encoderUnavailable,
            ])
    }
}
