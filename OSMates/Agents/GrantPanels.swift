import AppKit

@MainActor
enum FolderPanel {
    static func choose() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.url : nil
    }
}

// An app's own executable for an app, any other file as it is.
@MainActor
enum ProgramPanel {
    static func choose() -> String? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        panel.message = String(localized: "Choose the program that runs OSMates’ MCP server.")
        panel.prompt = String(localized: "Choose")
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        let program = url.pathExtension == "app" ? Bundle(url: url)?.executableURL ?? url : url
        return program.resolvingSymlinksInPath().path(percentEncoded: false)
    }
}
