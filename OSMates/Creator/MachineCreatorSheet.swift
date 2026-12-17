import OSMatesApplication
import OSMatesDomain
import OSMatesInterface
import OSMatesLanguageModel
import OSMatesPresentation
import SwiftUI

// `.form` is a fixed 470 x 400 sheet, so the creator takes its own size.
struct MachineCreatorSheet: View {
    // File > Import Machine… opens the import's form and its panel; a dropped machine comes as a file (ADR-0117).
    var importing = false
    @Environment(LibraryModel.self) private var library
    @Environment(WelcomeWindowModel.self) private var welcome
    @Environment(WindowRequests.self) private var requests
    @Environment(\.dismiss) private var dismiss
    @State private var creator: MachineCreatorModel?
    // Apple's on-device model drafts from the person's words; the sheet hides it while the model is unavailable
    // (ADR-0201).
    @State private var assistant: SetupAssistantModel?

    var body: some View {
        Group {
            if let creator {
                MachineCreatorView(
                    creator: creator, host: .app(for: creator), waitingFile: requests.creationFile?.name,
                    dropped: requests.requestCreation, assistant: assistant
                ) { job in
                    // A file opened while the welcome shows makes its first machine; Help's walk-through takes none
                    // (ADR-0236).
                    if let journey = welcome.journey, journey.opening != .help, journey.machine.creations.isEmpty {
                        Task { await journey.machine.adopt(job, from: creator) }
                    } else {
                        Task { await library.handOff(job, from: creator) }
                    }
                    dismiss()
                } cancel: {
                    dismiss()
                } madeFromTemplate: { machine in
                    let starts = creator.startsWhenReady
                    Task { await library.madeFromTemplate(machine, starts: starts) }
                    dismiss()
                }
                .interactiveDismissDisabled(creator.isCreating)
                .opens(requests.creationFile, with: creator) { _ = requests.takeCreationFile() }
            } else {
                ProgressView()
                    .accessibilityLabel(Text("Loading Systems"))
                    .frame(
                        minWidth: MachineCreatorView.minimumSize.width, idealWidth: MachineCreatorView.idealSize.width,
                        minHeight: MachineCreatorView.minimumSize.height,
                        idealHeight: MachineCreatorView.idealSize.height)
            }
        }
        .presentationSizing(.fitted)
        .task {
            guard creator == nil,
                let model = library.makeCreator(
                    defaultUser: GuestUserName.suggested(from: NSUserName()), availableKeys: PublicKeys.available())
            else { return }
            creator = model
            assistant = SetupAssistantModel(drafter: SystemLanguageModelDrafter())
            if let id = requests.takeCreatorTemplate(),
                let template = model.templateMachines.first(where: { $0.id == id })
            {
                model.choose(template)
            } else if importing, let choice = model.importChoice {
                model.choose(choice)
                ImportPanel.choose { url in
                    let opened = ChosenFiles.opened(url, as: [.machine])
                    Task { await model.open(opened) }
                }
            }
            await model.load()
        }
        // A machine made or deleted elsewhere while the form is open changes which names are taken.
        .onChange(of: library.nameIndex) { _, index in creator?.taken = index }
    }
}

extension View {
    // A file opened with OSMates, or dropped on the library or the list, once the creator can take it (ADR-0122).
    func opens(_ file: OpenedFile?, with creator: MachineCreatorModel, taken: @escaping () -> Void) -> some View {
        modifier(CreatorFile(creator: creator, file: file, taken: taken))
    }
}

private struct CreatorFile: ViewModifier {
    let creator: MachineCreatorModel
    let file: OpenedFile?
    let taken: () -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: file?.id, initial: true) { open() }
            .onChange(of: creator.step) { open() }
            .onChange(of: creator.isCreating) { open() }
            // A system made from such a file takes the one that waits; another keeps its new form.
            .onChange(of: creator.choice?.id) {
                if let file, creator.asks(for: file) { open() }
            }
    }

    private func open() {
        guard let file, creator.takes(file) else { return }
        taken()
        Task { await creator.open(file) }
    }
}

// The public keys in ~/.ssh, which a Linux machine's account can log in with.
enum PublicKeys {
    static func available() -> [String] {
        let folder = FileManager.default.homeDirectoryForCurrentUser.appending(
            path: ".ssh", directoryHint: .isDirectory)
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "pub" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .compactMap(read)
    }

    // A file chosen in the open panel, which may sit outside the app's reach without its scope.
    static func read(_ url: URL) -> String? {
        let accessing = url.startAccessingSecurityScopedResource()
        defer {
            if accessing { url.stopAccessingSecurityScopedResource() }
        }
        let key = try? String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        return key?.isEmpty == false ? key : nil
    }
}
