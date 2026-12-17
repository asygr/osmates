import OSMatesDomain
import SwiftUI

// The security key's sheet on the machine window: the site, the machine and the account, which the person picks
// among several, then Touch ID or the Mac's password after the action button (ADR-0199).
public struct SecurityKeyQuestionView: View {
    let question: SecurityKeyQuestion
    let isVerifying: Bool
    let cancel: () -> Void
    let confirm: (Int?) -> Void
    @State private var account: Int? = 0

    public init(
        question: SecurityKeyQuestion, isVerifying: Bool, cancel: @escaping () -> Void,
        confirm: @escaping (Int?) -> Void
    ) {
        self.question = question
        self.isVerifying = isVerifying
        self.cancel = cancel
        self.confirm = confirm
    }

    private var accounts: [String] {
        if case .signIn(_, let accounts) = question.purpose, accounts.count > 1 { accounts } else { [] }
    }

    public var body: some View {
        SheetPage(width: SheetWidth.narrow) {
            SymbolTitle(
                symbol: "key.horizontal.fill", title: SecurityKeyWords.title(question.purpose),
                lead: SecurityKeyWords.message(question))
            if !accounts.isEmpty {
                ChoiceList(
                    label: String(localized: "Account", bundle: .module),
                    choices: accounts.indices.map {
                        ChoiceList.Choice(
                            id: $0, title: SecurityKeyWords.account(accounts[$0]), symbol: "person.crop.circle",
                            identifier: "securityKey.account.\($0)")
                    },
                    selection: $account
                )
                .disabled(isVerifying)
                .accessibilityIdentifier("securityKey.account")
            }
            FormDetail(SecurityKeyWords.confirms)
        } leading: {
            if isVerifying {
                WaitingSpinner(label: String(localized: "Waiting for Touch ID or your password", bundle: .module))
            }
        } buttons: {
            Button(action: cancel) {
                Text("Cancel", bundle: .module)
            }
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier("securityKey.cancel")
            confirmButton
                .disabled(isVerifying)
                .accessibilityIdentifier("securityKey.confirm")
        }
    }

    // Return never starts an erase.
    @ViewBuilder private var confirmButton: some View {
        if question.purpose == .erase {
            Button(SecurityKeyWords.action(question.purpose), role: .destructive) { confirm(nil) }
        } else {
            Button(SecurityKeyWords.action(question.purpose)) { confirm(accounts.isEmpty ? nil : account) }
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
        }
    }
}
