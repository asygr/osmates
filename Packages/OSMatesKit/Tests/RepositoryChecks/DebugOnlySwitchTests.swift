import Foundation
import Testing

// release.sh refuses a Release app with the Windows clones' Secure Boot switch or the 3D driver it leaves to the guest
// (ADR-0193 point 11).
@Suite(.timeLimit(.minutes(1))) struct DebugOnlySwitchTests {
    static let repository = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    // release.sh's check of a Release app, whose programs here are text.
    static func checkRelease(carrying names: [String: String]) throws -> ReleaseNotesTests.Outcome {
        let folder = try ReleaseNotesTests.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        for program in ReleaseReportsTests.programs {
            let file = folder.appending(path: program)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(("$s13OSMatesDomain" + (names[program] ?? "")).utf8).write(to: file)
        }
        return try ReleaseNotesTests.release("check_debug_switches \"$OUT/OSMates.app\"", in: folder)
    }

    @Test func aReleaseWithoutTheSwitchesPasses() throws {
        let outcome = try Self.checkRelease(carrying: [:])
        #expect(outcome.status == 0, "\(outcome.error)")
    }

    @Test(arguments: ReleaseReportsTests.programs, ["19DeveloperSecureBootO", "ownGraphicsDriver"])
    func aReleaseThatCarriesASwitchIsRefused(_ program: String, _ name: String) throws {
        let outcome = try Self.checkRelease(carrying: [program: " $s13OSMatesDomain" + name])
        #expect(outcome.status == 1 && outcome.error.contains("only a Debug build has"), "\(outcome.error)")
    }
}
