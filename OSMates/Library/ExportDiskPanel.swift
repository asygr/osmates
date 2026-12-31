import AppKit
import OSMatesDomain
import OSMatesInterface
import OSMatesPresentation
import OSMatesXPC
import SwiftUI

// Export Disk…: the save panel with the format and, for a machine whose import brought other disks, which disk. The app
// opens the file without truncating it; osmatesd checks it, empties it and writes the disk, and the Overview's Storage
// shows its progress (ADR-0147 point 8).
@MainActor
enum ExportDiskPanel {
    static func run(for entry: LibraryEntry, in model: LibraryModel) {
        let panel = NSSavePanel()
        panel.title = String(localized: "Export Disk")
        panel.prompt = String(localized: "Export")
        panel.canCreateDirectories = true
        var choice = DiskExportChoice(diskCount: entry.diskCount)
        panel.nameFieldStringValue = entry.name
        let naming = ExportedFileName { choice.fileName(from: $0) }
        panel.delegate = naming
        let options = NSHostingView(rootView: ExportDiskOptions(choice) { choice = $0 })
        options.sizingOptions = [.intrinsicContentSize]
        options.frame = NSRect(origin: .zero, size: options.fittingSize)
        options.setAccessibilityLabel(String(localized: "Export Options"))
        panel.accessoryView = options
        let response = withExtendedLifetime(naming) { panel.runModal() }
        guard response == .OK, let url = panel.url else { return }
        let chosen = choice
        do {
            // The panel asked before a file is replaced.
            let opened = try HandedFiles.create(url, replacing: true)
            Task {
                let written = await model.exportDisk(entry, as: chosen.format, disk: chosen.disk, into: opened.file)
                if !written, opened.created {
                    try? FileManager.default.removeItem(at: url)
                }
            }
        } catch {
            model.report(.export, machine: entry.name, error: error)
        }
    }
}

// Gives the file its extension at Save, before the panel asks about replacing one. A name with .img or .qcow2 written
// into an open panel is saved as .dmg or with no extension (macOS 27.0.1).
@MainActor
private final class ExportedFileName: NSObject, NSOpenSavePanelDelegate {
    private let fileName: (String) -> String

    init(_ fileName: @escaping (String) -> String) {
        self.fileName = fileName
    }

    func panel(_ sender: Any, userEnteredFilename filename: String, confirmed okFlag: Bool) -> String? {
        fileName(filename)
    }
}
