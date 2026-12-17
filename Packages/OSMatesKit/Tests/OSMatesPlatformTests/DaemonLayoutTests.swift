import Foundation
import OSMatesContracts
import OSMatesPlatform
import Testing

@Suite struct DaemonLayoutTests {
    static let app = URL(filePath: "/Applications/OSMates.app", directoryHint: .isDirectory)
    static let executable = app.appending(path: UpdateBootstrap.bundleProgram)

    @Test func findsTheAppThreeFoldersAboveItsBundle() {
        let layout = DaemonLayout(executable: Self.executable)
        #expect(
            layout.executable.path == "/Applications/OSMates.app/Contents/Helpers/osmatesd.app/Contents/MacOS/osmatesd")
        #expect(layout.bundle.path == "/Applications/OSMates.app/Contents/Helpers/osmatesd.app")
        #expect(layout.application.path == Self.app.path)
    }

    @Test func findsTheHelpersAndResourcesOfItsApp() {
        let layout = DaemonLayout(executable: Self.executable)
        #expect(layout.helpers.path == "/Applications/OSMates.app/Contents/Helpers")
        #expect(layout.resources.path == "/Applications/OSMates.app/Contents/Resources")
        #expect(layout.workerApplication.path == "/Applications/OSMates.app/Contents/Helpers/OSMatesWorker.app")
        #expect(layout.commandLineTool.path == "/Applications/OSMates.app/Contents/Helpers/osmates")
    }

    // Run through a link to the app, osmatesd reads the app the link names.
    @Test func resolvesLinksToItsExecutable() throws {
        let folder = FileManager.default.temporaryDirectory.appending(
            path: "DaemonLayoutTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = folder.appending(path: "OSMates.app", directoryHint: .isDirectory)
        let program = app.appending(path: UpdateBootstrap.bundleProgram)
        try FileManager.default.createDirectory(
            at: program.deletingLastPathComponent(), withIntermediateDirectories: true)
        #expect(FileManager.default.createFile(atPath: program.path, contents: Data()))
        let link = folder.appending(path: "Linked.app")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: app)

        let layout = DaemonLayout(executable: link.appending(path: UpdateBootstrap.bundleProgram))
        #expect(layout.application.path == app.resolvingSymlinksInPath().path)
        #expect(layout.resources.path == app.resolvingSymlinksInPath().appending(path: "Contents/Resources").path)
    }

    // v0.7.0-beta.1's osmatesd was Contents/Helpers/osmatesd, which its LaunchAgent and login job name and where this
    // build keeps the launcher of osmatesd's program. Both paths read the same app, and the agents of this build name
    // the program in its bundle (ADR-0260 point 21).
    @Test func readsTheSameAppAsTheEarlierProgram() {
        let earlier = Self.app.appending(path: UpdateBootstrap.earlierBundleProgram)
        #expect(AppSignature.launchPath(executable: earlier).path == Self.app.path)
        #expect(DaemonLayout(executable: Self.executable).application.path == Self.app.path)
        #expect(UpdateBootstrap.bundleProgram != UpdateBootstrap.earlierBundleProgram)
        #expect(UpdateBootstrap.bundleProgram.hasPrefix("Contents/Helpers/osmatesd.app/"))
    }
}
