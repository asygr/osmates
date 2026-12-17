import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// Signing out frees no place by itself; removing this Mac is off while its file holds it (ADR-0164 point 18).
struct AccountSignOutSheet: View {
    @Environment(AccountModel.self) private var account
    @Environment(\.dismiss) private var dismiss
    @State private var removesThisMac = false

    var body: some View {
        SheetPage(width: SheetWidth.narrow) {
            PageTitle(
                title: AccountWords.signOutQuestion(email: account.status?.email),
                lead: AccountWords.signOut(heldUntil: account.thisMacOfflineUntil), font: .title2
            )
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("settings.account.signOut.summary")
            VStack(alignment: .leading, spacing: 4) {
                Toggle(isOn: $removesThisMac) {
                    Text("Also remove this Mac from the account", bundle: .module)
                }
                .controlSize(.large)
                .disabled(!account.canRemoveThisMacOnSignOut)
                .accessibilityIdentifier("settings.account.signOut.removeThisMac")
                FormDetail(AccountWords.alsoRemove(account.status, heldUntil: account.thisMacOfflineUntil))
            }
        } leading: {
            if account.isBusy {
                WaitingSpinner(label: String(localized: "Signing Out", bundle: .module))
            }
        } buttons: {
            Button(role: .cancel) {
                dismiss()
            } label: {
                Text("Cancel", bundle: .module)
            }
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier("settings.account.signOut.cancel")
            // Return leaves it: it ends what the account gives this Mac.
            Button {
                Task { await signOut() }
            } label: {
                Text("Sign Out", bundle: .module)
            }
            .buttonStyle(.glassProminent)
            .disabled(account.isBusy)
            .accessibilityIdentifier("settings.account.signOut.confirm")
        }
        .accountFailure(account)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings.account.signOutSheet")
    }

    private func signOut() async {
        await account.signOut(removingThisMac: removesThisMac && account.canRemoveThisMacOnSignOut)
        if !account.isSignedIn {
            dismiss()
        }
    }
}
