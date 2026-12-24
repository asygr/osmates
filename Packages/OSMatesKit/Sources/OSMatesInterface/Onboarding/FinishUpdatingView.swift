import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// Finish Updating OSMates: what the earlier osmatesd still runs, and what happens to each (ADR-0093 point 17).
public struct FinishUpdatingView: View {
    @Environment(UpdateModel.self) private var update

    public init() {}

    public var body: some View {
        SheetPage {
            PageTitle(
                title: String(localized: "Finish Updating OSMates", bundle: .module),
                lead: UpdateWords.lead(update.rows), font: .title2)
            UpdateRows(editable: true)
        } notice: {
            if let failure = update.failure {
                UpdateFailureLabel(failure)
            }
        } buttons: {
            Button {
                update.later()
            } label: {
                Text("Later", bundle: .module)
            }
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier("update.later")
            Button {
                Task { await update.finish() }
            } label: {
                Text("Finish Update", bundle: .module)
            }
            .buttonStyle(.glassProminent)
            .keyboardShortcut(update.canFinish ? KeyboardShortcut.defaultAction : nil)
            .disabled(!update.canFinish)
            .accessibilityIdentifier("update.finish")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("update.sheet")
    }
}

// The machines, jobs and creations the earlier osmatesd runs, in the plan's order: the state in the shared words, what
// happens to it, and its choice, or its step once the update goes on.
struct UpdateRows: View {
    @Environment(UpdateModel.self) private var update
    let editable: Bool

    var body: some View {
        VStack(spacing: 16) {
            ForEach(update.rows) { row in
                ItemRow(symbol: UpdateWords.symbolName(of: row.kind)) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: row.name)
                            .accessibilityIdentifier("update.name.\(row.id)")
                        Text(verbatim: UpdateWords.state(of: row))
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("update.state.\(row.id)")
                    }
                } detail: {
                    // What the earlier osmatesd says of this step, in English (ADR-0275 point 7).
                    if let note = row.reason ?? row.why?.description(in: .app) {
                        Text(verbatim: note)
                            .accessibilityIdentifier("update.note.\(row.id)")
                    } else if row.step == .holds, let choice = row.choice {
                        Text(verbatim: UpdateWords.outcome(of: choice))
                    }
                } control: {
                    control(row)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Machines and Jobs", bundle: .module))
        .accessibilityIdentifier("update.rows")
    }

    // The choices while the person can still choose, the choice read only in the library's view, else the step.
    @ViewBuilder private func control(_ row: UpdateModel.Row) -> some View {
        if editable, !row.choices.isEmpty, row.step == .holds || row.step == .failed {
            Picker(selection: choice(of: row)) {
                ForEach(row.choices, id: \.self) { choice in
                    Text(verbatim: UpdateWords.label(of: choice)).tag(choice)
                }
            } label: {
                Text("What happens to \(row.name)", bundle: .module)
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .fixedSize()
            .accessibilityIdentifier("update.choice.\(row.id)")
        } else if let step = UpdateWords.progress(of: row.step) {
            Text(verbatim: step)
                .accessibilityIdentifier("update.step.\(row.id)")
        } else if let choice = row.choice {
            Text(verbatim: UpdateWords.label(of: choice))
                .accessibilityIdentifier("update.chosen.\(row.id)")
        }
    }

    private func choice(of row: UpdateModel.Row) -> Binding<UpdateChoice> {
        Binding(
            get: { row.choice ?? row.choices.first ?? .wait },
            set: { update.choose($0, for: row.id) })
    }
}

// osmatesd's or the transition's words, after a warning symbol in the system's colors.
struct UpdateFailureLabel: View {
    let failure: FailureReason

    init(_ failure: FailureReason) {
        self.failure = failure
    }

    var body: some View {
        Label {
            Text(verbatim: failure.description(in: .app))
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
                .symbolRenderingMode(.multicolor)
                .accessibilityHidden(true)
        }
        .accessibilityIdentifier("update.failure")
    }
}
