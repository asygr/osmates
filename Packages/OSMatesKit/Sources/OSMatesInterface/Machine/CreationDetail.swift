import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// A machine being made, laid out as a made one: the live screen while a system installs, its step and how far it is in
// the welcome's words (ADR-0232), and Stop Creating…, Resume and Delete (ADR-0155 point 9, ADR-0257). The page takes
// only the file the creation needs (ADR-0122).
public struct CreationDetail: View {
    @Environment(\.libraryHandlers) private var handlers
    @Environment(\.overviewHandlers) private var overview
    @Environment(\.openURL) private var openURL
    private let entry: LibraryEntry
    private let screen: CGImage?
    private let refusal: Explanation?

    // `refusal` says why a dropped file is not the one the creation needs.
    public init(_ entry: LibraryEntry, thumbnail: MachineThumbnail? = nil, refusal: Explanation? = nil) {
        self.entry = entry
        self.refusal = refusal
        screen =
            entry.showsLiveScreen ? thumbnail.flatMap { ThumbnailImages.shared.image(of: entry.id, $0) } : nil
    }

    public var body: some View {
        ScreenLedPage(screen: screen, name: entry.name) {
            PageHeading(title: entry.name) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(verbatim: entry.systemTitle ?? LibraryWords.system(entry.system))
                    if entry.progress == nil {
                        MachineStatusLabel(entry.status, system: entry.system)
                            .accessibilityIdentifier("creation.status")
                    }
                }
            } detail: {
                EmptyView()
            } actions: {
                EmptyView()
            }
            if let progress = entry.progress {
                ProgressView(value: progress.fraction) {
                    Text(verbatim: CreationWords.phase(progress, system: entry.system))
                        .font(.headline)
                } currentValueLabel: {
                    if let started = entry.creation?.startedAt {
                        Text(verbatim: CreationWords.started(started))
                    }
                }
                .accessibilityIdentifier("creation.progress")
            }
            if let reason = entry.installationPause {
                Notice(symbol: "pause.circle", text: reason.description(in: .app))
            }
            if case .interrupted(let interruption) = entry.state {
                Notice(
                    warning: "exclamationmark.triangle.fill", text: OverviewWords.interruption(interruption),
                    identifier: "creation.interruption")
            }
            if let refusal, entry.needsInstallationFile {
                ExplanationView(refusal)
                    .accessibilityIdentifier("creation.droppedFile")
            }
            // osmatesd starts it once it is made (ADR-0233).
            if entry.creation?.request.start != nil, entry.canCancel {
                Text("It starts when it’s ready, even if you quit OSMates.", bundle: .module)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("creation.startsWhenReady")
            }
            let stop = entry.actions.item(.stopCreating)
            if stop.isEnabled {
                MachineActionButton(item: stop, entry: entry, identifier: "creation.stop")
                    .controlSize(.large)
            }
            // Under the reason they answer.
            if entry.actions.item(.delete).isEnabled || entry.failurePage != nil || entry.canResume {
                GlassEffectContainer(spacing: 12) {
                    ButtonRow { actions }
                        .buttonStyle(.glass)
                }
                .controlSize(.extraLarge)
            }
        }
        // Takes the drop before the library's, which would open a creator (ADR-0122).
        .dropDestination(for: URL.self, isEnabled: entry.needsInstallationFile && handlers.isAvailable) { urls, _ in
            overview.tookDrop(urls, "creation.interruption")
            guard let url = urls.first(where: \.isFileURL) else { return }
            overview.dropFile(url, entry)
        }
        .dropConfiguration { _ in .oneFile }
    }

    @ViewBuilder private var actions: some View {
        let delete = entry.actions.item(.delete)
        if delete.isEnabled {
            MachineActionButton(item: delete, entry: entry, identifier: "creation.delete")
        }
        // A refused file's creation waits for the right one, with the page to get it (ADR-0104).
        if let page = entry.failurePage {
            Button(RecoveryAction.openPage(page).title()) { openURL(page.url) }
                .accessibilityIdentifier("creation.downloadPage")
        }
        if entry.canResume {
            Button(resumeTitle) {
                if entry.needsInstallationFile {
                    overview.chooseFile(entry)
                } else {
                    handlers.perform(.resumeCreation, entry)
                }
            }
            .buttonStyle(.glassProminent)
            .disabled(!handlers.isAvailable)
            .help(MachineAction.resumeCreation.help)
            .accessibilityIdentifier("creation.resume")
        }
    }

    private var resumeTitle: String {
        entry.needsInstallationFile
            ? String(localized: "Choose the File and Resume…", bundle: .module) : MachineAction.resumeCreation.title
    }
}

// What the machine being made was asked for.
public struct CreationInspector: View {
    private let entry: LibraryEntry
    private let layoutNames: [String: String]

    public init(_ entry: LibraryEntry, layoutNames: [String: String] = [:]) {
        self.entry = entry
        self.layoutNames = layoutNames
    }

    public var body: some View {
        Form {
            if let request = entry.creation?.request {
                Section(String(localized: "Settings", bundle: .module)) {
                    ValueRow(request.cpuCount.formatted()) { Text("CPUs", bundle: .module) }
                    ValueRow(Formats.size(request.memorySize)) { Text("Memory", bundle: .module) }
                    ValueRow(Formats.size(request.diskSize)) { Text("Disk", bundle: .module) }
                    ValueRow(CreatorWords.display(entry.display)) { Text("Display", bundle: .module) }
                    if let edition = entry.creation?.windowsSetup {
                        WindowsEditionRows(setup: edition)
                    }
                    if let url = request.imageURL {
                        ValueRow(ImageURL.shown(url)) { Text("Image", bundle: .module) }
                    } else if let file = entry.creation?.installationFile {
                        ValueRow(file.name, identifier: "creation.file") {
                            request.image == MachineTemplate.linuxImage.id
                                ? Text("Image", bundle: .module) : Text("Installation File", bundle: .module)
                        }
                    }
                }
                LocaleSection(
                    configuration: nil, macOS: entry.creation?.macOSLocale, windows: entry.creation?.windowsSetup,
                    guest: nil, layoutNames: layoutNames)
            }
        }
        .formStyle(.grouped)
    }
}
