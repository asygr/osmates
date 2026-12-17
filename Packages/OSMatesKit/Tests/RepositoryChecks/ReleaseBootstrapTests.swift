import Foundation
import Testing

// scripts/release/release.sh checks that the release carries the LaunchAgents update-bootstrap.json names, each with its
// program signed as osmatesd requires, and the program that earlier releases' osmatesd agents name (ADR-0093 point 4,
// ADR-0260 point 21).
@Suite(.timeLimit(.minutes(1))) struct ReleaseBootstrapTests {
    static let agents = [
        "OSMatesDaemon/com.osmates.OSMates.Daemon.plist", "OSMatesDaemon/com.osmates.OSMates.Login.plist",
        "OSMatesRemoteHelper/com.osmates.OSMates.Remote.plist",
    ]
    static let daemon = "osmatesd.app/Contents/MacOS/osmatesd"
    static let programs = [
        daemon: "com.osmates.OSMates.Daemon", "osmatesd": "com.osmates.OSMates.Daemon",
        "osmates-remoted": "com.osmates.OSMates.Remote",
    ]

    // The repository's property lists in a release folder's app, and a small program for each, signed ad hoc.
    static func app(signing identifiers: [String: String] = programs, leavingOut agent: String? = nil) throws -> URL {
        let folder = try ReleaseNotesTests.folder()
        let contents = folder.appending(path: "OSMates.app/Contents")
        let agentsFolder = contents.appending(path: "Library/LaunchAgents")
        let helpers = contents.appending(path: "Helpers")
        for url in [agentsFolder, helpers] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        for path in agents where path != agent {
            let source = ReleaseNotesTests.repository.appending(path: path)
            try FileManager.default.copyItem(at: source, to: agentsFolder.appending(path: source.lastPathComponent))
        }
        for (name, identifier) in identifiers {
            let program = helpers.appending(path: name)
            try FileManager.default.createDirectory(
                at: program.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: URL(filePath: "/usr/bin/true"), to: program)
            let codesign = Process()
            codesign.executableURL = URL(filePath: "/usr/bin/codesign")
            codesign.arguments = ["--force", "--sign", "-", "--identifier", identifier, program.path]
            codesign.standardError = FileHandle.nullDevice
            try codesign.run()
            codesign.waitUntilExit()
            #expect(codesign.terminationStatus == 0, "codesign \(name)")
        }
        return folder
    }

    static func check(_ folder: URL) throws -> ReleaseNotesTests.Outcome {
        try ReleaseNotesTests.release("check_bootstrap \"$OUT/OSMates.app\"", in: folder)
    }

    @Test func acceptsTheBootstrapsAgentsAndPrograms() throws {
        let folder = try Self.app()
        defer { try? FileManager.default.removeItem(at: folder) }
        let outcome = try Self.check(folder)
        #expect(outcome.status == 0, "\(outcome.error)")
    }

    @Test func refusesAnAppWithoutRemotesAgent() throws {
        let folder = try Self.app(leavingOut: Self.agents[2])
        defer { try? FileManager.default.removeItem(at: folder) }
        let outcome = try Self.check(folder)
        #expect(outcome.status == 1, "\(outcome.error)")
        #expect(
            outcome.error.contains(
                "the app does not carry Contents/Library/LaunchAgents/com.osmates.OSMates.Remote.plist"),
            "\(outcome.error)")
    }

    // An agent that names another Label or BundleProgram than the bootstrap's, though each program is there.
    @Test func refusesAnAgentThatNamesAnotherLabelOrProgram() throws {
        for (key, value) in [
            ("BundleProgram", "Contents/Helpers/\(Self.daemon)"), ("Label", "com.osmates.OSMates.Login"),
        ] {
            let folder = try Self.app()
            defer { try? FileManager.default.removeItem(at: folder) }
            let plist = folder.appending(
                path: "OSMates.app/Contents/Library/LaunchAgents/com.osmates.OSMates.Remote.plist")
            var agent = try #require(
                try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil)
                    as? [String: Any])
            let expected = try #require(agent[key] as? String)
            agent[key] = value
            try PropertyListSerialization.data(fromPropertyList: agent, format: .xml, options: 0).write(to: plist)
            let outcome = try Self.check(folder)
            #expect(outcome.status == 1, "\(outcome.error)")
            #expect(
                outcome.error.contains("com.osmates.OSMates.Remote.plist's \(key) is '\(value)', not '\(expected)'"),
                "\(outcome.error)")
        }
    }

    // osmatesd's agents name its program in its bundle, which carries its profile; the earlier path is no program of
    // the app's (ADR-0260 point 21).
    @Test func refusesAnAgentThatNamesOsmatesdsEarlierProgram() throws {
        let folder = try Self.app()
        defer { try? FileManager.default.removeItem(at: folder) }
        let plist = folder.appending(path: "OSMates.app/Contents/Library/LaunchAgents/com.osmates.OSMates.Daemon.plist")
        var agent = try #require(
            try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil) as? [String: Any])
        agent["BundleProgram"] = "Contents/Helpers/osmatesd"
        try PropertyListSerialization.data(fromPropertyList: agent, format: .xml, options: 0).write(to: plist)
        let outcome = try Self.check(folder)
        #expect(outcome.status == 1, "\(outcome.error)")
        #expect(
            outcome.error.contains(
                "com.osmates.OSMates.Daemon.plist's BundleProgram is 'Contents/Helpers/osmatesd', not"
                    + " 'Contents/Helpers/\(Self.daemon)'"),
            "\(outcome.error)")
    }

    // A release whose osmatesd is the bare program of earlier releases, outside its bundle.
    @Test func refusesAnOsmatesdOutsideItsBundle() throws {
        let folder = try Self.app(signing: [
            "osmatesd": "com.osmates.OSMates.Daemon", "osmates-remoted": "com.osmates.OSMates.Remote",
        ])
        defer { try? FileManager.default.removeItem(at: folder) }
        let outcome = try Self.check(folder)
        #expect(outcome.status == 1, "\(outcome.error)")
        #expect(
            outcome.error.contains(
                "com.osmates.OSMates.Daemon.plist names Contents/Helpers/\(Self.daemon), which the app does not carry"),
            "\(outcome.error)")
    }

    @Test func refusesAnAgentWhoseProgramIsMissing() throws {
        let folder = try Self.app(signing: [Self.daemon: "com.osmates.OSMates.Daemon"])
        defer { try? FileManager.default.removeItem(at: folder) }
        let outcome = try Self.check(folder)
        #expect(outcome.status == 1, "\(outcome.error)")
        #expect(
            outcome.error.contains(
                "com.osmates.OSMates.Remote.plist names Contents/Helpers/osmates-remoted, which the app does not carry"),
            "\(outcome.error)")
    }

    // launchd runs the agent of a build before osmatesd's bundle only from the earlier path, and only a program signed as
    // osmatesd, which its launch constraint names.
    @Test func refusesAnAppWithoutOsmatesdsEarlierProgram() throws {
        let folder = try Self.app(signing: Self.programs.filter { $0.key != "osmatesd" })
        defer { try? FileManager.default.removeItem(at: folder) }
        let outcome = try Self.check(folder)
        #expect(outcome.status == 1, "\(outcome.error)")
        #expect(
            outcome.error.contains(
                "the app does not carry Contents/Helpers/osmatesd, which agents that a build before osmatesd's bundle"
                    + " registered name"),
            "\(outcome.error)")
    }

    @Test func refusesAnEarlierProgramSignedAsAnotherProgram() throws {
        var programs = Self.programs
        programs["osmatesd"] = "com.osmates.OSMates.Remote"
        let folder = try Self.app(signing: programs)
        defer { try? FileManager.default.removeItem(at: folder) }
        let outcome = try Self.check(folder)
        #expect(outcome.status == 1, "\(outcome.error)")
        #expect(
            outcome.error.contains(
                "Contents/Helpers/osmatesd is signed as 'com.osmates.OSMates.Remote', not com.osmates.OSMates.Daemon"),
            "\(outcome.error)")
    }

    @Test func refusesAHelperSignedAsAnotherProgram() throws {
        let folder = try Self.app(
            signing: [Self.daemon: "com.osmates.OSMates.Daemon", "osmates-remoted": "com.osmates.OSMates.Daemon"])
        defer { try? FileManager.default.removeItem(at: folder) }
        let outcome = try Self.check(folder)
        #expect(outcome.status == 1, "\(outcome.error)")
        #expect(
            outcome.error.contains(
                "osmates-remoted is signed as 'com.osmates.OSMates.Daemon', not com.osmates.OSMates.Remote"),
            "\(outcome.error)")
    }
}
