import Foundation
import PackagePlugin

@main struct CheckContract: BuildToolPlugin {
    func createBuildCommands(context: PluginContext, target: any Target) async throws -> [Command] {
        let document = context.package.directoryURL.deletingLastPathComponent().appending(path: "openapi.yaml")
        let output = context.pluginWorkDirectoryURL.appending(path: "CheckedDocument.swift")
        return [
            .buildCommand(
                displayName: "Check openapi.yaml", executable: try context.tool(named: "contract-check").url,
                arguments: ["check", document.path(percentEncoded: false), output.path(percentEncoded: false)],
                inputFiles: [document], outputFiles: [output])
        ]
    }
}
