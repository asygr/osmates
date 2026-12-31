import OSMatesApplication
import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// What the machine's filter decided lately, newest first, with Allow… on each refusal a rule would let through, which
// shows the rule in a sheet before it adds it (ADR-0086 decision 15).
public struct NetworkActivityView: View {
    public static let defaultSize = CGSize(width: 720, height: 420)

    @Bindable private var model: NetworkActivityModel
    @FocusState private var isFocused: Bool
    private let machine: String

    public init(model: NetworkActivityModel, machine: String) {
        self.model = model
        self.machine = machine
    }

    public var body: some View {
        content
            .frame(minWidth: 480, maxWidth: .infinity, minHeight: 240, maxHeight: .infinity)
            .toolbar {
                ToolbarItem {
                    Picker(selection: $model.filter) {
                        Text("All", bundle: .module).tag(NetworkActivityModel.Filter.all)
                        Text("Refused", bundle: .module).tag(NetworkActivityModel.Filter.refused)
                    } label: {
                        Text("Show", bundle: .module)
                    }
                    .pickerStyle(.segmented)
                    .help(Text("Show everything, or only what was refused", bundle: .module))
                    .accessibilityIdentifier("network.filter")
                }
            }
            .sheet(item: $model.allowing) { row in
                AllowDestinationSheet(model: model, row: row, machine: machine)
            }
            .task { await model.follow() }
    }

    @ViewBuilder private var content: some View {
        switch model.empty {
        case .notLimited?:
            MessagePage(symbol: "network", title: NetworkActivityWords.notShown, text: NetworkActivityWords.notLimited)
        case .noRefusals?:
            MessagePage(
                symbol: "checkmark.circle", title: NetworkActivityWords.noRefusals,
                text: NetworkActivityWords.noRefusalsDetail)
        case .noTraffic?:
            MessagePage(
                symbol: "network", title: NetworkActivityWords.noTraffic, text: NetworkActivityWords.noTrafficDetail)
        case nil:
            list
        }
    }

    private var list: some View {
        List(model.rows, selection: $model.selection.focusing($isFocused)) { row in
            NetworkActivityRow(row: row) { model.askToAllow(row.id) }
        }
        .listStyle(.inset)
        .focused($isFocused)
        .contextMenu(forSelectionType: NetworkActivityModel.Row.ID.self) { ids in
            let row = model.rows.first { ids.contains($0.id) }
            Button {
                model.askToAllow(row?.id)
            } label: {
                Text("Allow…", bundle: .module)
            }
            .disabled(row?.rule == nil)
        } primaryAction: { ids in
            model.askToAllow(ids.first)
        }
        .accessibilityLabel(Text("Network Activity", bundle: .module))
        .accessibilityIdentifier("network.activity")
    }
}

private struct NetworkActivityRow: View {
    let row: NetworkActivityModel.Row
    let allow: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: NetworkActivityWords.symbol(row.result))
                .font(.title3)
                .symbolRenderingMode(row.result == .refused ? .multicolor : .hierarchical)
                .foregroundStyle(row.result == .refused ? .primary : .secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: NetworkActivityWords.place(row))
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(Text(verbatim: NetworkActivityWords.place(row)))
                Text(verbatim: NetworkActivityWords.detail(row))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(row.time, format: .dateTime.hour().minute().second())
                .monospacedDigit()
                .foregroundStyle(.secondary)
            if row.rule != nil {
                Button(action: allow) {
                    Text("Allow…", bundle: .module)
                }
                .controlSize(.large)
                .help(Text("Add a rule that lets this destination through", bundle: .module))
                .accessibilityLabel(Text("Allow \(NetworkActivityWords.place(row))…", bundle: .module))
                .accessibilityIdentifier("network.allow")
            }
        }
        .padding(.vertical, 6)
    }
}

// The rule Allow… adds, said in words and given as Machine Settings lists it. Allow is not the default button, so
// Return adds nothing; the sheet keeps osmatesd's refusal in place.
struct AllowDestinationSheet: View {
    @Bindable var model: NetworkActivityModel
    let row: NetworkActivityModel.Row
    let machine: String

    var body: some View {
        SheetPage(width: SheetWidth.narrow) {
            if let rule = row.rule {
                PageTitle(
                    title: NetworkActivityWords.allowQuestion(rule),
                    lead: NetworkActivityWords.allowMessage(machine: machine), font: .title2)
                Form {
                    LabeledContent {
                        Text(verbatim: rule.description)
                            .monospaced()
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    } label: {
                        Text("Rule", bundle: .module)
                    }
                }
                .dialogForm()
            }
        } notice: {
            if let failure = model.allowFailure {
                ExplanationView(failure)
            }
        } leading: {
            if model.isAllowing {
                WaitingSpinner(label: String(localized: "Adding the Rule", bundle: .module))
            }
        } buttons: {
            Group {
                Button(role: .cancel) {
                    model.cancelAllow()
                } label: {
                    Text("Cancel", bundle: .module)
                }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("network.allow.cancel")
                Button {
                    Task { await model.allow() }
                } label: {
                    Text("Allow", bundle: .module)
                }
                .accessibilityIdentifier("network.allow.confirm")
            }
            .disabled(model.isAllowing)
        }
        .interactiveDismissDisabled(model.isAllowing)
    }
}
