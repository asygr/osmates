import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// Pair a Mac…: the code is typed here, never shown, as the person reads it on the other Mac (ADR-0151 point 4).
public struct PairingSheet: View {
    @Environment(PairingModel.self) private var pairing
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var isTyping = false
    @FocusState private var codeFocused: Bool

    public init() {}

    public var body: some View {
        SheetPage(width: SheetWidth.narrow) {
            content
            if let failure = pairing.failure {
                ExplanationView(Explanation(failure))
                    .accessibilityIdentifier("pairing.failure")
            }
        } leading: {
            if isTyping {
                WaitingSpinner(label: String(localized: "Checking the Code", bundle: .module))
            }
        } buttons: {
            buttons
        }
        // Done is the default once it ended; Cancel answers Escape before.
        .onExitCommand(perform: isDone ? { dismiss() } : nil)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pairing.sheet")
    }

    @ViewBuilder private var content: some View {
        switch pairing.host {
        case .opening?, nil:
            title()
            WaitingLine(String(localized: "Opening the pairing window…", bundle: .module))
        case .waiting(let until)?:
            title(
                String(
                    localized: "On the other Mac, choose Connect to a Mac… in Settings > Remote and pick this Mac.",
                    bundle: .module)
            )
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("pairing.waiting")
            if let until {
                FormDetail(
                    String(
                        localized: "This Mac waits until \(until.formatted(date: .omitted, time: .shortened)).",
                        bundle: .module))
            }
        case .asking(let name, let fingerprint, let left, let wrong)?:
            title(String(localized: "Type the code “\(name)” shows.", bundle: .module))
            Form {
                LabeledContent {
                    ValueStack {
                        TextField(text: $code, prompt: Text("6 digits", bundle: .module)) {
                            Text("Code", bundle: .module)
                        }
                        .labelsHidden()
                        .monospacedDigit()
                        .focused($codeFocused)
                        .onSubmit(type)
                        .onAppear { codeFocused = true }
                        .accessibilityIdentifier("pairing.code")
                        if wrong {
                            ProblemLabel(
                                String(
                                    AttributedString(
                                        localized: "That isn’t the code. ^[\(left) try](inflect: true) left.",
                                        bundle: .module
                                    ).characters),
                                severity: .error
                            )
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("pairing.wrong")
                        }
                    }
                } label: {
                    Text("Code", bundle: .module)
                }
            }
            .dialogForm()
            PairingKeyNote(key: fingerprint.short, mac: name)
        case .paired(let mac)?:
            title(
                String(
                    localized: "Paired with “\(mac.name)”. Confirm on it that this Mac said so.", bundle: .module)
            )
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("pairing.paired")
        case .ended(let end)?:
            title()
            Warning(Text(verbatim: end.reason(in: .app)))
                .accessibilityIdentifier("pairing.ended")
        }
    }

    private func title(_ lead: String? = nil) -> PageTitle {
        PageTitle(title: String(localized: "Pair a Mac", bundle: .module), lead: lead, font: .title2)
    }

    @ViewBuilder private var buttons: some View {
        if isDone {
            Button {
                dismiss()
            } label: {
                Text("Done", bundle: .module)
            }
            .buttonStyle(.glassProminent)
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("pairing.close")
        } else {
            Button(role: .cancel) {
                dismiss()
            } label: {
                Text("Cancel", bundle: .module)
            }
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier("pairing.close")
            if case .asking? = pairing.host {
                Button(action: type) {
                    Text("Pair", bundle: .module)
                }
                .buttonStyle(.glassProminent)
                .disabled(PairingCode.typed(code) == nil || isTyping)
                .accessibilityIdentifier("pairing.submit")
            }
        }
    }

    private var isDone: Bool {
        switch pairing.host {
        case .paired?, .ended?: true
        default: false
        }
    }

    private func type() {
        guard PairingCode.typed(code) != nil, !isTyping else { return }
        isTyping = true
        let typed = code
        Task {
            await pairing.type(typed)
            code = ""
            isTyping = false
        }
    }
}

// The key to compare on both Macs, under the code each shows or takes.
struct PairingKeyNote: View {
    let key: String
    let mac: String

    var body: some View {
        Text("Its key is \(key). “\(mac)” shows this Mac’s key beside the code.", bundle: .module)
            .font(.callout)
            .foregroundStyle(.secondary)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }
}
