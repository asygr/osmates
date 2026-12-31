import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// Update macOS…: what Software Update offers the machine, the account's password when OSMates keeps none, then the
// save and the install as one job, which goes on when the sheet closes (ADR-0133). Software Update's titles are the
// guest's words, shown escaped (ADR-0102); osmatesd's sentences show as it gives them.
public struct UpdateMacOSSheet: View {
    // The first model stays for the sheet's life, as the library's view draws again.
    @State private var model: UpdateMacOSModel
    private let account: String?
    @Environment(\.dismiss) private var dismiss
    @FocusState private var passwordFocused: Bool

    public init(model: UpdateMacOSModel, account: String?) {
        _model = State(initialValue: model)
        self.account = account
    }

    public var body: some View {
        SheetPage {
            PageTitle(
                title: String(localized: "Update macOS in “\(model.machine)”", bundle: .module),
                lead: String(
                    localized: "It’s saved as a snapshot first. Nothing is installed if that fails.", bundle: .module),
                font: .title2)
            content
            FormDetail(
                String(
                    localized: "macOS restarts the machine to install, which can take 30 minutes or more.",
                    bundle: .module))
        } buttons: {
            buttons
        }
        // Escape always has an action: with none, SwiftUI keeps the key from Cancel while a text field has the focus.
        .onExitCommand { dismiss() }
        .task { await model.list() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("library.updateMacOSSheet")
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .listing:
            WaitingLine(
                model.progress?.text(in: .app).description
                    ?? String(localized: "Checking for macOS updates…", bundle: .module))
        case .listed(let result):
            offer(result)
        case .needsPassword(let result):
            offer(result, asksPassword: true)
        case .installing(let result):
            offer(result)
            VStack(alignment: .leading, spacing: 4) {
                WaitingLine(
                    model.progress?.text(in: .app).description
                        ?? String(localized: "Saving the machine…", bundle: .module))
                FormDetail(
                    String(localized: "The update goes on in the machine if you close this.", bundle: .module))
            }
        case .finished(let result):
            Text(verbatim: result.text(in: .app).description)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("updateMacOS.outcome")
        case .failed(let explanation):
            ExplanationView(explanation)
                .accessibilityIdentifier("updateMacOS.problem")
        }
    }

    @ViewBuilder private func offer(_ result: MacOSUpdateResult, asksPassword: Bool = false) -> some View {
        Form {
            LabeledContent {
                Text(verbatim: "macOS \(result.version)")
            } label: {
                Text("Installed", bundle: .module)
            }
            if let update = result.update {
                LabeledContent {
                    Text(verbatim: GuestText.inlineEscaped(update.title))
                        .fixedSize(horizontal: false, vertical: true)
                } label: {
                    Text("Update", bundle: .module)
                }
                .accessibilityIdentifier("updateMacOS.update")
                if let size = update.size {
                    LabeledContent {
                        Text(verbatim: Formats.fileSize(size))
                    } label: {
                        Text("Download", bundle: .module)
                    }
                }
            }
            if asksPassword {
                password
            }
        }
        .dialogForm()
        if result.update == nil {
            Text(verbatim: result.text(in: .app).description)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("updateMacOS.upToDate")
        } else if let upgrade = result.upgrade?.version {
            Notice(
                symbol: "info.circle",
                text: String(
                    localized:
                        "macOS \(upgrade.description) is offered as an upgrade. Install it from System Settings in the machine.",
                    bundle: .module))
        }
    }

    private var password: some View {
        LabeledContent {
            ValueStack {
                SecureField(text: $model.password) {
                    Text(verbatim: passwordLabel)
                }
                .labelsHidden()
                .textContentType(.password)
                .focused($passwordFocused)
                .onAppear { passwordFocused = true }
                .accessibilityIdentifier("updateMacOS.password")
                FormDetail(
                    String(
                        localized:
                            "OSMates keeps the password in your Keychain and gives it to Software Update in the machine.",
                        bundle: .module))
            }
        } label: {
            Text(verbatim: passwordLabel)
        }
    }

    private var passwordLabel: String {
        account.map { String(localized: "Password of “\($0)”", bundle: .module) }
            ?? String(localized: "Password", bundle: .module)
    }

    @ViewBuilder private var buttons: some View {
        if model.offersUpdate {
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(String(localized: "Update", bundle: .module)) {
                Task { await model.install() }
            }
            .buttonStyle(.glassProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(!model.canInstall)
            .accessibilityIdentifier("updateMacOS.update.button")
        } else {
            Button(String(localized: "Close", bundle: .module)) { dismiss() }
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
        }
    }
}
