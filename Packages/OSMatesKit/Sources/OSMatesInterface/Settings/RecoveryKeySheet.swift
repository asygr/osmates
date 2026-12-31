import OSMatesApplication
import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// Create Recovery Key…, from Settings > General or offered at a Windows machine's creation or first sealing: what it
// is for, then the key this once, shown while osmatesd keeps it and after it fails (ADR-0260 point 15).
public struct RecoveryKeySheet: View {
    @Environment(RecoveryKeyModel.self) private var model
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    let offer: RecoveryKeyOffer?

    public init(offer: RecoveryKeyOffer? = nil) {
        self.offer = offer
    }

    // Unknown reads as made, so that a new key is never offered as the first one.
    private var replaces: Bool { library.status?.recoveryKey.map { $0.made != false } ?? false }

    public var body: some View {
        SheetPage(width: SheetWidth.narrow) {
            if let made = model.made {
                shown(made)
            } else {
                intro
            }
        } leading: {
            if model.isMaking {
                WaitingSpinner(label: String(localized: "Making the recovery key", bundle: .module))
            }
        } buttons: {
            buttons
        }
        .onExitCommand(perform: cancel)
        .onDisappear {
            model.close()
            Task { await library.refreshStatus() }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("recoveryKey.sheet")
    }

    @ViewBuilder private var intro: some View {
        PageTitle(
            title: replaces
                ? String(localized: "Replace Recovery Key", bundle: .module)
                : String(localized: "Create Recovery Key", bundle: .module),
            lead: lead, font: .title2)
        Text(
            "OSMates shows the key once and keeps no copy. Keep it off this Mac, where you keep passwords.",
            bundle: .module
        )
        .fixedSize(horizontal: false, vertical: true)
        if replaces {
            Warning(
                Text(
                    "It replaces this Mac’s recovery key: the machines sealed again here no longer open with the one you have.",
                    bundle: .module))
        }
    }

    private var lead: String {
        switch offer {
        case .firstWindowsMachine:
            String(
                localized:
                    "Windows machines keep their TPM sealed with keys that only this Mac opens. A recovery key opens them on another Mac too, as after a restore from a backup.",
                bundle: .module)
        case .firstSealing:
            String(
                localized:
                    "OSMates now seals the TPM of your Windows machines with keys that only this Mac opens. A recovery key opens them on another Mac too, as after a restore from a backup.",
                bundle: .module)
        case nil:
            String(
                localized:
                    "A recovery key lets another Mac start this Mac’s Windows machines, as after a restore from a backup.",
                bundle: .module)
        }
    }

    @ViewBuilder private func shown(_ made: RecoveryKeyModel.Made) -> some View {
        PageTitle(
            title: String(localized: "Recovery Key", bundle: .module),
            lead: String(
                localized: "Write it down or keep it in a password manager now: OSMates can’t show it again.",
                bundle: .module),
            font: .title2)
        Text(verbatim: made.text)
            .monospaced()
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("recoveryKey.text")
        ButtonRow {
            Button {
                copyToPasteboard(made.text)
            } label: {
                Text("Copy Recovery Key", bundle: .module)
            }
            .accessibilityIdentifier("recoveryKey.copy")
        }
        .controlSize(.large)
        if let failure = model.failure {
            ExplanationView(Explanation(failure))
                .accessibilityIdentifier("recoveryKey.failure")
            Warning(
                Text(
                    "OSMates may have sealed some machines to this key already. Keep it, and try again.",
                    bundle: .module))
        }
        if let notResealed = made.resealing?.notResealed, !notResealed.isEmpty {
            Warning(
                Text(
                    "The TPM key of \(notResealed.formatted(.list(type: .and))) keeps the recovery key it had: this Mac couldn’t open or write it.",
                    bundle: .module))
        }
    }

    // Not Now skips an offered key; once the key is made, both only close.
    private func cancel() {
        if model.made == nil, offer != nil {
            Task { await model.skip() }
        }
        dismiss()
    }

    @ViewBuilder private var buttons: some View {
        if model.made == nil {
            Button(role: .cancel, action: cancel) {
                offer == nil ? Text("Cancel", bundle: .module) : Text("Not Now", bundle: .module)
            }
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier("recoveryKey.cancel")
            Button {
                Task { await model.create() }
            } label: {
                replaces
                    ? Text("Replace Recovery Key", bundle: .module) : Text("Create Recovery Key", bundle: .module)
            }
            .buttonStyle(.glassProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(model.isMaking)
            .accessibilityIdentifier("recoveryKey.create")
        } else if model.failure != nil {
            Button(role: .cancel) {
                dismiss()
            } label: {
                Text("Close", bundle: .module)
            }
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier("recoveryKey.close")
            Button {
                Task { await model.create() }
            } label: {
                Text("Try Again", bundle: .module)
            }
            .buttonStyle(.glassProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(model.isMaking)
            .accessibilityIdentifier("recoveryKey.tryAgain")
        } else {
            Button {
                dismiss()
            } label: {
                Text("Done", bundle: .module)
            }
            .buttonStyle(.glassProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(model.isMaking)
            .accessibilityIdentifier("recoveryKey.done")
        }
    }
}
