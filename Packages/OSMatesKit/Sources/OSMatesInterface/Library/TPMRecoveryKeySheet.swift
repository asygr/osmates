import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// Use Recovery Key…: the recovery key that covers the machine, in a secure field, which adds this Mac to the machine's
// key protector as `osmates vm authorize --recovery-key` does (ADR-0260 point 16).
public struct TPMRecoveryKeySheet: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var model: TPMRecoveryKeyModel
    @FocusState private var isFocused: Bool

    public init(model: TPMRecoveryKeyModel) {
        self.model = model
    }

    public var body: some View {
        SheetPage(width: SheetWidth.narrow) {
            PageTitle(
                title: String(localized: "Use the Recovery Key of “\(model.machine)”", bundle: .module),
                lead: String(
                    localized: """
                        The recovery key that OSMates showed on the Mac it came from, or when its roaming store was \
                        made. This Mac can then open its TPM.
                        """, bundle: .module),
                font: .title2)
            Form {
                LabeledContent {
                    ValueStack {
                        SecureField(text: $model.typed, prompt: Text(verbatim: "XXXX-XXXX-…")) {
                            Text("Recovery Key", bundle: .module)
                        }
                        .labelsHidden()
                        .focused($isFocused)
                        .onAppear { isFocused = true }
                        .onSubmit { use() }
                        .accessibilityIdentifier("tpmRecoveryKey.key")
                        if model.isNotAKey {
                            ProblemLabel(
                                String(localized: "That isn’t a recovery key.", bundle: .module), severity: .error)
                        }
                    }
                } label: {
                    Text("Recovery Key", bundle: .module)
                }
            }
            .dialogForm()
            if let failure = model.failure {
                ExplanationView(Explanation(failure))
                    .accessibilityIdentifier("tpmRecoveryKey.problem")
            }
        } leading: {
            if model.isSending {
                WaitingSpinner(label: String(localized: "Opening the TPM", bundle: .module))
            }
        } buttons: {
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(String(localized: "Use Recovery Key", bundle: .module)) { use() }
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!model.isKey || model.isSending)
                .accessibilityIdentifier("tpmRecoveryKey.use")
        }
        .onDisappear { model.close() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tpmRecoveryKey")
    }

    private func use() {
        guard model.isKey else { return }
        Task {
            if await model.use() { dismiss() }
        }
    }
}
