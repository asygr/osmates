import Foundation

// Where osmatesd finds what it takes from the app it runs from. Its executable is
// OSMates.app/Contents/Helpers/osmatesd.app/Contents/MacOS/osmatesd, links resolved: its bundle is in the app's Helpers
// as the worker's is, so the app is three folders above that bundle (ADR-0093 point 1, ADR-0260 point 21).
public struct DaemonLayout: Hashable, Sendable {
    public let executable: URL
    public let bundle: URL
    public let application: URL

    public init(executable: URL) {
        self.executable = executable.resolvingSymlinksInPath()
        bundle = self.executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        application = AppSignature.launchPath(helperBundle: bundle)
    }

    public var helpers: URL {
        application.appending(path: "Contents/Helpers", directoryHint: .isDirectory)
    }

    // The guest agents, GuestAgents.json and Windows' drivers.
    public var resources: URL {
        application.appending(path: "Contents/Resources", directoryHint: .isDirectory)
    }

    public var workerApplication: URL {
        helpers.appending(path: "OSMatesWorker.app", directoryHint: .isDirectory)
    }

    // ssh's ProxyCommand (ADR-0056).
    public var commandLineTool: URL {
        helpers.appending(path: "osmates")
    }
}
