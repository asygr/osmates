import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// New Machine: the systems at the leading side, the few questions of the one chosen beside them, and Customize… for
// the rest (ADR-0047, ADR-0258).
public struct MachineCreatorView: View {
    @Bindable var creator: MachineCreatorModel
    let host: CreatorHost
    let waitingFile: String?
    // A file dropped on the list, which opens as one opened with OSMates does.
    let dropped: (OpenedFile) -> Void
    let created: (JobStatus) -> Void
    let cancel: () -> Void
    // A template's clone, made at once without a job (ADR-0161).
    let madeFromTemplate: (MachineDetails) -> Void
    // Nil where no model drafts, as in a build without it (ADR-0201).
    let assistant: SetupAssistantModel?
    @State private var describes = false
    @State private var customizes = false
    @FocusState private var customizeFocused: Bool

    public static let minimumSize = CGSize(width: 720, height: 500)
    public static let idealSize = CGSize(width: 780, height: 580)

    public init(
        creator: MachineCreatorModel, host: CreatorHost, waitingFile: String?,
        dropped: @escaping (OpenedFile) -> Void, assistant: SetupAssistantModel? = nil,
        created: @escaping (JobStatus) -> Void, cancel: @escaping () -> Void,
        madeFromTemplate: @escaping (MachineDetails) -> Void = { _ in }
    ) {
        self.creator = creator
        self.host = host
        self.waitingFile = waitingFile
        self.dropped = dropped
        self.created = created
        self.cancel = cancel
        self.madeFromTemplate = madeFromTemplate
        self.assistant = assistant
    }

    public var body: some View {
        HStack(spacing: 0) {
            CreatorSystemList(
                creator: creator, host: host, offersAssistant: assistant?.isShown == true, selection: selection,
                dropped: dropped
            )
            .containerRelativeFrame(.horizontal) { width, _ in (width * 0.28).rounded() }
            .background(.background.secondary)
            pane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(
            minWidth: Self.minimumSize.width, idealWidth: Self.idealSize.width, maxWidth: .infinity,
            minHeight: Self.minimumSize.height, idealHeight: Self.idealSize.height, maxHeight: .infinity
        )
        .onAppear {
            assistant?.refresh()
            creator.selectFirst()
        }
        // A draft the sheet no longer shows fills nothing.
        .onDisappear { assistant?.stop() }
        .onChange(of: creator.selectedRow) { _, row in
            customizes = false
            if row != nil { describes = false }
        }
        .onChange(of: waitingFile) { _, file in
            if file != nil { customizes = false }
        }
        .onChange(of: creator.openedFile) { _, state in
            if state != nil { describes = false }
            if case .refused(let explanation) = state {
                AccessibilityNotification.Announcement(explanation.shown.description).post()
            }
        }
        .modifier(CreatorFailure(creator: creator))
        .onVolumesChange { await creator.loadVolumes() }
    }

    private var selection: Binding<String?> {
        Binding {
            describes ? CreatorSystemList.assistantID : creator.selectedRow
        } set: { row in
            guard let row else { return }
            if row == CreatorSystemList.assistantID {
                describes = true
                creator.back()
            } else {
                describes = false
                creator.select(row: row)
            }
        }
    }

    @ViewBuilder private var pane: some View {
        if describes, let assistant {
            SetupAssistantPage(assistant: assistant, creator: creator, cancel: cancel)
        } else if creator.step == .chooseSystem {
            openedFile
        } else if customizes {
            CreatorSettings(creator: creator, host: host)
                .safeAreaBar(edge: .bottom) {
                    ActionBar {
                        Button {
                            customizes = false
                        } label: {
                            Text("Done", bundle: .module)
                        }
                        .buttonStyle(.glassProminent)
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("creator.customize.done")
                    }
                }
                // Escape reaches onExitCommand only from a view in focus.
                .focusable(interactions: .edit)
                .focusEffectDisabled()
                .focused($customizeFocused)
                .onAppear { customizeFocused = true }
                .onExitCommand { customizes = false }
                .interactiveDismissDisabled()
        } else {
            CreatorPage(creator: creator, host: host) { customizes = true }
                .safeAreaBar(edge: .bottom) { bar }
        }
    }

    // A file opened with OSMates or dropped on the list, while osmatesd reads it or once it is refused.
    private var openedFile: some View {
        VStack {
            switch creator.openedFile {
            case .checking(let name):
                ProgressView {
                    Text("Checking “\(name)”…", bundle: .module)
                }
                .accessibilityIdentifier("creator.openedFile")
            case .refused(let explanation):
                ExplanationView(explanation)
                    .accessibilityIdentifier("creator.openedFile")
            case nil:
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .scenePadding()
        .safeAreaBar(edge: .bottom) {
            ActionBar { cancelButton }
        }
    }

    private var bar: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let waitingFile {
                Notice(
                    symbol: "doc", text: String(localized: "“\(waitingFile)” waits to open.", bundle: .module),
                    identifier: "creator.nextFile"
                ) {
                    Button {
                        creator.back()
                    } label: {
                        Text("Open Instead", bundle: .module)
                    }
                    .disabled(creator.isCreating)
                    .help(Text("Replace this form with the file’s", bundle: .module))
                    .accessibilityIdentifier("creator.openNextFile")
                }
                .scenePadding(.horizontal)
            }
            ActionBar {
                cancelButton
                Button {
                    Task { await create() }
                } label: {
                    (creator.isImport ? Text("Import", bundle: .module) : Text("Create", bundle: .module))
                        .opacity(creator.isCreating ? 0 : 1)
                        .overlay {
                            if creator.isCreating {
                                ProgressView()
                                    .controlSize(.small)
                                    .accessibilityLabel(Text("Creating", bundle: .module))
                            }
                        }
                }
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!creator.canCreate)
                .accessibilityIdentifier("creator.create")
            }
        }
    }

    // While Create waits for osmatesd, its job may still start: the sheet stays until it answers.
    private var cancelButton: some View {
        Button(role: .cancel) {
            if creator.isPulling {
                Task { await creator.cancelPull() }
            } else {
                cancel()
            }
        } label: {
            Text("Cancel", bundle: .module)
        }
        .keyboardShortcut(.cancelAction)
        .disabled(creator.isCreating && !creator.isPulling)
        .accessibilityIdentifier("creator.cancel")
    }

    private func create() async {
        if creator.chosenTemplate != nil {
            if let machine = await creator.createFromTemplate() {
                madeFromTemplate(machine)
            }
        } else if creator.chosenImage != nil {
            if let machine = await creator.createFromImage() {
                madeFromTemplate(machine)
            }
        } else if let job = await creator.create() {
            created(job)
        }
    }
}

private struct CreatorFailure: ViewModifier {
    @Bindable var creator: MachineCreatorModel

    func body(content: Content) -> some View {
        content.alert(
            Text("The machine could not be created", bundle: .module),
            isPresented: Binding(get: { creator.failure != nil }, set: { if !$0 { creator.failure = nil } })
        ) {
            Button(role: .cancel) {
            } label: {
                Text("OK", bundle: .module)
            }
            .keyboardShortcut(.defaultAction)
        } message: {
            Text(verbatim: creator.failure.map { Explanation($0).shown.description } ?? "")
        }
    }
}

// The same settings by themselves, as Customize… of the welcome's first machine shows them.
public struct CreatorSettingsSheet: View {
    private let creator: MachineCreatorModel
    private let host: CreatorHost
    private let done: () -> Void

    public init(creator: MachineCreatorModel, host: CreatorHost, done: @escaping () -> Void) {
        self.creator = creator
        self.host = host
        self.done = done
    }

    public var body: some View {
        CreatorSettings(creator: creator, host: host, isAlone: true)
            .modifier(CreatorFailure(creator: creator))
            .task { await creator.loadSettings() }
            .onVolumesChange { await creator.loadVolumes() }
            .safeAreaBar(edge: .bottom) {
                ActionBar {
                    Button(action: done) {
                        Text("Done", bundle: .module)
                    }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("creator.customize.done")
                }
            }
            .onExitCommand(perform: done)
            .frame(
                minWidth: 520, idealWidth: 560, maxWidth: .infinity,
                minHeight: MachineCreatorView.minimumSize.height, idealHeight: MachineCreatorView.idealSize.height,
                maxHeight: .infinity)
    }
}
