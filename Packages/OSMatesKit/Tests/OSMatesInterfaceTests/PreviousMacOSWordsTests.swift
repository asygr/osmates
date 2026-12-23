import Foundation
import OSMatesDomain
import OSMatesPresentation
import Testing

@testable import OSMatesInterface

// ADR-0221: what a Mac before macOS 27 lacks reads as nested virtualization's note does, in the interface's words.
struct PreviousMacOSWordsTests {
    @Test func newMachineSaysTheSameAndNamesTheEngineThatHas3D() {
        let needs = CreatorWords.acceleratedGraphicsNeedsMacOS(otherEngineHasIt: false)
        #expect(needs == MachineSettingsWords.acceleratedGraphics(.off))
        #expect(CreatorWords.acceleratedGraphicsNeedsMacOS(otherEngineHasIt: true).hasPrefix(needs + " "))
        #expect(CreatorWords.needsMacOS(.linuxSecureBootOnVirtualization) == MachineSettingsWords.secureBoot(.off))
    }

    // The interface's words are the domain's, with the typographic apostrophe.
    @Test func eachVisibleFeatureReadsAsTheDomainSaysIt() {
        for feature in MacOSFeature.allCases where feature.spoken != nil || feature == .macOS27Guests {
            #expect(
                CreatorWords.needsMacOS(feature)
                    == HostMacOS.unavailable(feature).replacingOccurrences(of: "'", with: "’"), "\(feature)")
        }
    }
}
