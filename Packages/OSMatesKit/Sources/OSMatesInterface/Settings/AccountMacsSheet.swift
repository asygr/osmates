import OSMatesApplication
import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// The account's Macs, this one first; removing this Mac signs it out, a Mac its file holds stays (ADR-0164 point 18).
struct AccountMacsSheet: View {
    @Environment(AccountModel.self) private var account
    @Environment(\.dismiss) private var dismiss
    @State private var removing: AccountMac?

    var body: some View {
        SheetPage {
            PageTitle(
                title: String(localized: "The Account’s Macs", bundle: .module),
                lead: AccountWords.macsLead(limit: account.status?.macLimit), font: .title2)
            content
        } buttons: {
            Button {
                dismiss()
            } label: {
                Text("Done", bundle: .module)
            }
            .buttonStyle(.glassProminent)
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("settings.account.macs.done")
        }
        .onExitCommand { dismiss() }
        .task { await account.readMacs() }
        // Removing this Mac signs it out, which leaves no list to show.
        .onChange(of: account.isSignedIn) { _, isSignedIn in
            if !isSignedIn {
                dismiss()
            }
        }
        .confirmationDialog(
            Text(verbatim: removing.map(AccountWords.removeQuestion) ?? ""),
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            titleVisibility: .visible, presenting: removing
        ) { mac in
            Button(role: .destructive) {
                Task { await account.remove(mac) }
            } label: {
                Text("Remove", bundle: .module)
            }
        } message: { mac in
            Text(verbatim: AccountWords.removeMessage(mac))
        }
        .accountFailure(account)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings.account.macsSheet")
    }

    @ViewBuilder private var content: some View {
        if let macs = account.macs {
            if macs.isEmpty {
                Text("The account has no Mac yet.", bundle: .module)
            } else {
                VStack(spacing: 16) {
                    ForEach(macs) { mac in
                        row(mac)
                    }
                }
            }
            FormDetail(AccountWords.macsNote)
        } else if let problem = account.macsProblem {
            Notice(
                warning: "exclamationmark.triangle.fill",
                title: String(localized: "Can’t Read the Account’s Macs", bundle: .module),
                text: Explanation(problem).shown.description, identifier: "settings.account.macs.failure"
            ) {
                Button {
                    Task { await account.readMacs() }
                } label: {
                    Text("Try Again", bundle: .module)
                }
                .accessibilityIdentifier("settings.account.macs.tryAgain")
            }
        } else {
            WaitingLine(String(localized: "Reading the account’s Macs…", bundle: .module))
        }
    }

    private func row(_ mac: AccountMac) -> some View {
        let held = account.heldOffline(mac)
        return ItemRow(symbol: "macmini") {
            Text(verbatim: mac.name)
        } detail: {
            let detail = AccountWords.mac(mac, heldUntil: held)
            if !detail.isEmpty {
                Text(verbatim: detail)
            }
        } control: {
            Button {
                removing = mac
            } label: {
                Text("Remove…", bundle: .module)
            }
            .disabled(!account.canRemove(mac) || account.isBusy)
            .help(Text(verbatim: AccountWords.removeHelp(mac, heldUntil: held)))
            .accessibilityLabel(Text(verbatim: AccountWords.remove(mac)))
            .accessibilityIdentifier("settings.account.macs.remove.\(mac.id)")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings.account.macs.\(mac.id)")
    }
}
