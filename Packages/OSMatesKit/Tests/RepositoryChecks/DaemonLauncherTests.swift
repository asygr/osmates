import Foundation
import Testing

// OSMatesDaemonLauncher/main.c, the program at osmatesd's earlier path, compiled into an app's Helpers beside a stand-in
// for osmatesd.app's program that prints what it ran with (ADR-0260 point 21).
@Suite(.timeLimit(.minutes(1))) struct DaemonLauncherTests {
    struct Run {
        var status: Int32
        var identifier: Int32
        var output: String
        var error: String
    }

    struct Layout {
        let folder: URL
        var helpers: URL { folder.appending(path: "OSMates.app/Contents/Helpers") }
        var launcher: URL { helpers.appending(path: "osmatesd") }
        var program: URL { helpers.appending(path: "osmatesd.app/Contents/MacOS/osmatesd") }
        // A folder with an osmatesd.app of its own, which the launcher must not run.
        var elsewhere: URL { folder.appending(path: "elsewhere") }
    }

    static let standIn = """
        #!/bin/sh
        echo "program=$0"
        echo "pid=$$"
        echo "probe=$OSMATES_LAUNCHER_PROBE"
        for argument in "$@"; do echo "argument=$argument"; done
        """

    static func layout(withProgram: Bool = true) throws -> Layout {
        let manager = FileManager.default
        let temporary = manager.temporaryDirectory.appending(path: "osmates-launcher-\(UUID().uuidString)")
        try manager.createDirectory(at: temporary, withIntermediateDirectories: true)
        // The launcher reads its own path as the kernel has it, with /var's link resolved.
        let real = try #require(realpath(temporary.path, nil))
        defer { free(real) }
        let layout = Layout(folder: URL(filePath: String(cString: real), directoryHint: .isDirectory))
        try manager.createDirectory(at: layout.helpers, withIntermediateDirectories: true)
        let compile = Process()
        compile.executableURL = URL(filePath: "/usr/bin/xcrun")
        compile.arguments = [
            "clang", "-arch", "arm64", "-Os", "-Wall", "-Wextra", "-Werror",
            ReleaseNotesTests.repository.appending(path: "OSMatesDaemonLauncher/main.c").path, "-o",
            layout.launcher.path,
        ]
        try compile.run()
        compile.waitUntilExit()
        #expect(compile.terminationStatus == 0, "clang")
        var programs = [
            layout.elsewhere.appending(path: "osmatesd.app/Contents/MacOS/osmatesd"): "#!/bin/sh\necho decoy\n"
        ]
        if withProgram {
            programs[layout.program] = standIn
        }
        for (url, text) in programs {
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
            try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        return layout
    }

    static func run(_ program: URL, _ arguments: [String], from directory: URL) throws -> Run {
        let process = Process()
        process.executableURL = program
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.environment = ["OSMATES_LAUNCHER_PROBE": "kept", "PATH": directory.path]
        let output = Pipe()
        let error = Pipe()
        process.standardOutput = output
        process.standardError = error
        try process.run()
        let identifier = process.processIdentifier
        let printed = output.fileHandleForReading.readDataToEndOfFile()
        let complaint = error.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return Run(
            status: process.terminationStatus, identifier: identifier, output: String(decoding: printed, as: UTF8.self),
            error: String(decoding: complaint, as: UTF8.self))
    }

    // The same process runs osmatesd.app's program with the arguments and environment launchd gave, whatever the working
    // directory and PATH hold.
    @Test func runsOsmatesdsProgramInTheBundleBesideIt() throws {
        let layout = try Self.layout()
        defer { try? FileManager.default.removeItem(at: layout.folder) }
        let run = try Self.run(layout.launcher, ["--login", "two words"], from: layout.elsewhere)
        #expect(run.status == 0, "\(run.error)")
        #expect(
            run.output.split(separator: "\n").map(String.init) == [
                "program=\(layout.program.path)", "pid=\(run.identifier)", "probe=kept", "argument=--login",
                "argument=two words",
            ], "\(run.output)")
    }

    // A link to it elsewhere still runs the program beside the launcher's own file.
    @Test func findsTheBundleFromItsOwnFileThroughALink() throws {
        let layout = try Self.layout()
        defer { try? FileManager.default.removeItem(at: layout.folder) }
        let link = layout.elsewhere.appending(path: "osmatesd")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: layout.launcher)
        let run = try Self.run(link, [], from: layout.elsewhere)
        #expect(run.status == 0, "\(run.error)")
        #expect(run.output.hasPrefix("program=\(layout.program.path)\n"), "\(run.output)")
    }

    @Test func saysWhichProgramIsMissing() throws {
        let layout = try Self.layout(withProgram: false)
        defer { try? FileManager.default.removeItem(at: layout.folder) }
        let run = try Self.run(layout.launcher, [], from: layout.elsewhere)
        #expect(run.status == 72, "EX_OSFILE: \(run.status)")
        #expect(run.output.isEmpty, "\(run.output)")
        #expect(
            run.error.contains("osmatesd: cannot run \(layout.program.path): No such file or directory"),
            "\(run.error)")
    }
}
