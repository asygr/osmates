import OSMatesDomain
import OSMatesPresentation
import SwiftUI
import UniformTypeIdentifiers

// The machine ID to make a file for on the account's page, and the import, which osmatesd checks (ADR-0164 point 18).
struct ActivateWithoutInternetSheet: View {
    // The account's page names it osmates-offline-<12 hex digits>.jwt.
    static let activationFile = UTType(filenameExtension: "jwt", conformingTo: .data) ?? .data

    @Environment(AccountModel.self) private var account
    @Environment(\.dismiss) private var dismiss
    @State private var choosesFile = false

    var body: some View {
        SheetPage {
            PageTitle(
                title: String(localized: "Activate Without Internet", bundle: .module),
                lead: String(localized: "With a file your account makes for this Mac.", bundle: .module),
                font: .title2)
            Text(verbatim: AccountWords.activationSteps(account.status))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("settings.account.activate.steps")
            if let machineID = account.status?.machineID {
                Form {
                    LabeledContent {
                        ValueStack {
                            Text(verbatim: AccountWords.lines(of: machineID))
                                .monospaced()
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("settings.account.machineID")
                            Button {
                                copyToPasteboard(machineID)
                            } label: {
                                Text("Copy", bundle: .module)
                            }
                            .help(Text(verbatim: AccountWords.copyMachineIDHelp(account.status)))
                            .accessibilityIdentifier("settings.account.machineID.copy")
                        }
                    } label: {
                        Text("Machine ID", bundle: .module)
                    }
                }
                .dialogForm()
            }
            FormDetail(
                String(
                    localized:
                        "The machine ID is derived from this Mac’s hardware UUID, which never leaves the Mac. The file holds this Mac’s plan, and its place on the account, until the day it names.",
                    bundle: .module))
        } leading: {
            if account.isBusy {
                WaitingSpinner(label: String(localized: "Importing the Activation File", bundle: .module))
            }
        } buttons: {
            Button(role: .cancel) {
                dismiss()
            } label: {
                Text("Cancel", bundle: .module)
            }
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier("settings.account.activate.cancel")
            Button {
                choosesFile = true
            } label: {
                Text("Import Activation File…", bundle: .module)
            }
            .buttonStyle(.glassProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(account.isBusy)
            .accessibilityIdentifier("settings.account.activate.import")
        }
        .fileImporter(isPresented: $choosesFile, allowedContentTypes: [Self.activationFile]) { result in
            guard case .success(let file) = result else { return }
            Task {
                if await account.importFile(at: file) {
                    dismiss()
                }
            }
        }
        .accountFailure(account)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings.account.activateSheet")
    }
}
