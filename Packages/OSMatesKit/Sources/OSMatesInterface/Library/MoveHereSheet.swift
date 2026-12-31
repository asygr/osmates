import OSMatesApplication
import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// File > Move Machine Here…: the machines of this Mac's stores that aren't here, by store. A machine another Mac has
// moves after the forced move's question, and can download ahead first (ADR-0260 points 11 and 23).
public struct MoveHereSheet: View {
    @Bindable private var model: MoveHereModel
    private let ask: LibraryModel.ForcedMoveQuestion
    private let perform: (RecoveryAction) -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var nameFocused: Bool
    @FocusState private var listFocused: Bool

    public init(
        model: MoveHereModel, ask: @escaping LibraryModel.ForcedMoveQuestion,
        perform: @escaping (RecoveryAction) -> Void
    ) {
        self.model = model
        self.ask = ask
        self.perform = perform
    }

    public var body: some View {
        SheetPage(width: SheetWidth.narrow) {
            PageTitle(
                title: String(localized: "Move a Machine Here", bundle: .module),
                lead: String(localized: "Machines in your stores that aren’t on this Mac.", bundle: .module),
                font: .title2)
            content
            if let problem = model.problem {
                ExplanationView(Explanation(problem), perform: performHere)
                    .accessibilityIdentifier("moveHere.problem")
            } else if let problem = model.library.roamingProblem {
                ExplanationView(Explanation(problem), perform: perform)
                    .accessibilityIdentifier("moveHere.problem")
                Button(String(localized: "Try Again", bundle: .module)) { Task { await model.load() } }
                    .accessibilityIdentifier("moveHere.tryAgain")
            }
        } buttons: {
            buttons
        }
        // Close is the default while a move runs; Cancel answers Escape before.
        .onExitCommand(perform: model.running != nil ? { dismiss() } : nil)
        .task { await model.load() }
        .onDisappear { model.isShown = false }
        .onChange(of: model.isDone) { _, done in
            if done { dismiss() }
        }
        .onChange(of: model.problem.map { Explanation($0).kind }) { _, kind in
            if kind == .wrongInput, model.needsBundle { nameFocused = true }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("library.moveHereSheet")
    }

    @ViewBuilder private var content: some View {
        if let job = model.job {
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: job.fraction) {
                    Text(verbatim: job.title)
                        .font(.headline)
                } currentValueLabel: {
                    Text(verbatim: job.activity?.text(in: .app).description ?? "")
                }
                .accessibilityIdentifier("moveHere.progress")
                FormDetail(
                    job.kind == .prefetch
                        ? String(localized: "The download goes on if you close this.", bundle: .module)
                        : String(localized: "The move goes on if you close this.", bundle: .module))
            }
        } else if model.isLoading {
            WaitingLine(String(localized: "Reading your stores…", bundle: .module))
        } else if !model.hasStores {
            ContentUnavailableView {
                Label(String(localized: "No Stores", bundle: .module), systemImage: "externaldrive.badge.icloud")
            } description: {
                Text("Add a store in Roaming settings to move machines between your Macs.", bundle: .module)
            } actions: {
                Button(RecoveryAction.roamingSettings(store: nil).title()) { perform(.roamingSettings(store: nil)) }
            }
        } else if model.machines.isEmpty {
            ContentUnavailableView(
                String(localized: "No Machines to Move", bundle: .module), systemImage: "checkmark.circle",
                description: Text("Every machine in your stores is on this Mac.", bundle: .module))
        } else {
            list
            if model.needsBundle {
                bundleForm
            }
        }
    }

    private var list: some View {
        List(selection: $model.selection.focusing($listFocused)) {
            ForEach(model.stores, id: \.self) { store in
                Section(store) {
                    ForEach(model.machines.filter { $0.store == store }, id: \.roamingID) { status in
                        row(status)
                            .tag(status.roamingID)
                    }
                }
            }
        }
        .focused($listFocused)
        .frame(minHeight: 180)
        .accessibilityIdentifier("moveHere.list")
    }

    private func row(_ status: RoamingMachineStatus) -> some View {
        let place = RoamingPlace(status)
        return ItemRow(symbol: MachineStatus.Phase.away(place).symbolName) {
            Text(verbatim: status.name)
        } detail: {
            Text(verbatim: status.problem?.shown.problem.description ?? MachineStatus.Phase.away(place).title())
        } control: {
            if let prefetched = status.prefetched {
                Text("\(Formats.fileSize(prefetched)) downloaded", bundle: .module)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("moveHere.row.\(status.roamingID)")
    }

    private var bundleForm: some View {
        Form {
            LabeledContent {
                ValueStack {
                    TextField(text: $model.name) {
                        Text("Name", bundle: .module)
                    }
                    .labelsHidden()
                    .focused($nameFocused)
                    .accessibilityIdentifier("moveHere.name")
                    if model.isNameTaken {
                        ProblemLabel(
                            String(localized: "A machine of this Mac has this name.", bundle: .module),
                            severity: .error)
                    }
                }
            } label: {
                Text("Name", bundle: .module)
            }
            LabeledContent {
                ValueStack {
                    VolumePicker(
                        volumes: model.volumes,
                        selection: Binding(get: { model.chosenVolume?.id }, set: { model.volume = $0 })
                    ) {
                        Text("Volume", bundle: .module)
                    }
                    .labelsHidden()
                    .fixedSize()
                    .accessibilityIdentifier("moveHere.volume")
                    if let note = VolumeWords.attachNote(model.volumes) {
                        FormDetail(note)
                    }
                }
            } label: {
                Text("Volume", bundle: .module)
            }
        }
        .dialogForm()
    }

    // Take Here… of the sheet's own failure moves the chosen machine again, here, with its progress.
    private func performHere(_ action: RecoveryAction) {
        if case .moveHere = action {
            Task { await model.moveHere(asking: ask) }
        } else {
            perform(action)
        }
    }

    @ViewBuilder private var buttons: some View {
        if model.running != nil {
            // There is nothing to stop until osmatesd started the job.
            Button(String(localized: "Stop", bundle: .module)) { Task { await model.stop() } }
                .buttonStyle(.glass)
                .disabled(model.job == nil)
                .help(String(localized: "Stop; the machine stays where it is", bundle: .module))
                .accessibilityIdentifier("moveHere.stop")
            Button(String(localized: "Close", bundle: .module)) { dismiss() }
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("moveHere.close")
        } else {
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            if model.canDownloadAhead {
                Button(String(localized: "Download Ahead", bundle: .module)) {
                    Task { await model.downloadAhead() }
                }
                .buttonStyle(.glass)
                .disabled(model.isChosenHeld)
                .help(String(localized: "Download what a move would, so the move takes less time", bundle: .module))
                .accessibilityIdentifier("moveHere.downloadAhead")
            }
            if model.isElsewhere {
                Button(String(localized: "Take Here…", bundle: .module)) { Task { await model.moveHere(asking: ask) } }
                    .buttonStyle(.glassProminent)
                    .disabled(!model.canMove)
                    .accessibilityIdentifier("moveHere.move")
            } else {
                Button(String(localized: "Move Here", bundle: .module)) { Task { await model.moveHere(asking: ask) } }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canMove)
                    .accessibilityIdentifier("moveHere.move")
            }
        }
    }
}
