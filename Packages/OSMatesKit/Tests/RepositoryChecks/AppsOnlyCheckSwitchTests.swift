import Foundation
import Testing

@Suite struct AppsOnlyCheckSwitchTests {
    // The guest checks' channel into the apps-only view, by its default's name or a type's (ADR-0249 point 16).
    @Test(arguments: ReleaseReportsTests.programs, ["AppsOnlyCheck", "13AppsOnlyCheckC"])
    func aReleaseThatCarriesTheChannelIsRefused(_ program: String, _ name: String) throws {
        let outcome = try DebugOnlySwitchTests.checkRelease(carrying: [program: " $s13OSMatesWorker" + name])
        #expect(outcome.status == 1 && outcome.error.contains("only a Debug build has"), "\(outcome.error)")
    }
}
