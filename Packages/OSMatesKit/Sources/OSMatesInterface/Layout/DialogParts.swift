import SwiftUI

extension Form {
    // A dialog's rows: labels in their own column, large controls, on the sheet's own background (ADR-0259).
    func dialogForm() -> some View {
        formStyle(.columns).controlSize(.large)
    }
}

// A few options as large toggle buttons, one chosen. The arrows move between them as in a radio group (ADR-0231).
struct ChoiceList<ID: Hashable>: View {
    struct Choice: Identifiable {
        let id: ID
        let title: String
        var detail: String?
        let symbol: String
        var identifier = ""
    }

    let label: String
    let choices: [Choice]
    @Binding var selection: ID?
    @FocusState private var focused: ID?
    // The widest label, which every button takes, so the symbols and titles line up also where a detail wraps.
    @State private var labelWidth: CGFloat = 0

    var body: some View {
        VStack(spacing: 8) {
            ForEach(choices) { choice in
                Toggle(isOn: isChosen(choice.id)) {
                    Label {
                        words(choice)
                    } icon: {
                        icon(choice)
                    }
                    .padding(.vertical, 4)
                    .frame(minWidth: labelWidth, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) {
                        $0.size.width
                    } action: {
                        labelWidth = max(labelWidth, $0)
                    }
                }
                .focused($focused, equals: choice.id)
                .accessibilityIdentifier(choice.identifier)
            }
        }
        .toggleStyle(.button)
        .buttonBorderShape(.roundedRectangle)
        .buttonSizing(.flexible)
        .controlSize(.extraLarge)
        .onKeyPress(keys: [.upArrow, .downArrow]) { press in
            move(by: press.key == .upArrow ? -1 : 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: label))
    }

    // Secondary on the selected fill is blue on blue, so the detail keeps the label's color.
    private func words(_ choice: Choice) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: choice.title)
                .font(.headline)
            if let detail = choice.detail {
                Text(verbatim: detail)
                    .font(.body)
            }
        }
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // As wide as the widest symbol of the list.
    private func icon(_ choice: Choice) -> some View {
        ZStack {
            ForEach(choices) { Image(systemName: $0.symbol).hidden() }
            Image(systemName: choice.symbol)
        }
        .accessibilityHidden(true)
    }

    // A click on the chosen one keeps it.
    private func isChosen(_ id: ID) -> Binding<Bool> {
        Binding {
            selection == id
        } set: { isOn in
            if isOn { selection = id }
        }
    }

    private func move(by step: Int) -> KeyPress.Result {
        guard let index = choices.firstIndex(where: { $0.id == focused ?? selection }) else { return .ignored }
        let next = choices[min(max(index + step, 0), choices.count - 1)].id
        selection = next
        focused = next
        return .handled
    }
}

// A question's symbol beside what it asks.
struct SymbolTitle: View {
    let symbol: String
    let title: String
    var lead: String?

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: symbol)
                .font(.largeTitle)
                .imageScale(.large)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            PageTitle(title: title, lead: lead, font: .title2)
        }
    }
}

// One item of a dialog's short list: its symbol, its name over what it says, and its control.
struct ItemRow<Title: View, Detail: View, Control: View>: View {
    let symbol: String
    @ViewBuilder let title: () -> Title
    @ViewBuilder let detail: () -> Detail
    @ViewBuilder let control: () -> Control

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                title()
                    .font(.headline)
                detail()
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            control()
                .controlSize(.large)
        }
    }
}

// What a dialog waits for, where its answer will show.
struct WaitingLine: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text(verbatim: text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

// The same beside a dialog's buttons, for VoiceOver alone, since the button just pressed says it.
struct WaitingSpinner: View {
    let label: String

    var body: some View {
        ProgressView()
            .controlSize(.small)
            .accessibilityLabel(Text(verbatim: label))
    }
}
