import OSMatesDomain
import OSMatesScreenWire
import Testing

// The module imports nothing of the Mac, so its reasons are a table of their own beside RemoteViewReason's.
@Suite(.timeLimit(.minutes(1))) struct ScreenWireTests {
    @Test func everyReasonForNoPictureHasTheGuestAgentsByte() {
        // These two refuse a view before it has a socket.
        let refusals: Set<RemoteViewReason> = [.notRunning, .tooManyViews]
        let reasons = Dictionary(
            uniqueKeysWithValues: RemoteViewReason.allCases.filter { !refusals.contains($0) }.map {
                ($0.rawValue, $0.code)
            })
        #expect(reasons == Dictionary(uniqueKeysWithValues: NoPicture.allCases.map { ("\($0)", $0.rawValue) }))
        #expect(refusals.allSatisfy { NoPicture(rawValue: $0.code) == nil })
    }
}
