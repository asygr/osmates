import OSMatesApplication
import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// No badge, countdown or nag, and no token: osmatesd signs in (ADR-0164 point 18).
public struct AccountSettingsView: View {
    enum Sheet: String, Identifiable {
        case macs, activate, signOut, teamReport

        var id: String { rawValue }
    }

    @Environment(AccountModel.self) private var account
    @Environment(\.openURL) private var openURL
    @State private var sheet: Sheet?
    private let licenseAgreement: URL

    // `licenseAgreement`: the official app's terms on osmates.com.
    public init(licenseAgreement: URL) {
        self.licenseAgreement = licenseAgreement
    }

    public var body: some View {
        Group {
            switch account.reading {
            case .reading:
                ProgressView()
                    .accessibilityLabel(Text("Reading This Mac’s Edition", bundle: .module))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let reason):
                ContentUnavailableView {
                    Label {
                        Text("Edition Unavailable", bundle: .module)
                    } icon: {
                        Image(systemName: "person.crop.circle.badge.exclamationmark")
                    }
                } description: {
                    Text(verbatim: reason.shown.description)
                } actions: {
                    Button {
                        Task { await account.refresh() }
                    } label: {
                        Text("Try Again", bundle: .module)
                    }
                    .accessibilityIdentifier("settings.account.tryAgain")
                }
                .accessibilityIdentifier("settings.account.unavailable")
            case .read(let entitlement):
                form(entitlement)
            }
        }
        .task { await account.refresh() }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .macs: AccountMacsSheet().environment(account)
            case .activate: ActivateWithoutInternetSheet().environment(account)
            case .signOut: AccountSignOutSheet().environment(account)
            case .teamReport: TeamReportSheet().environment(account)
            }
        }
        .accountFailure(account, isActive: sheet == nil)
    }

    @ViewBuilder private func form(_ entitlement: Entitlement) -> some View {
        let signedIn = account.status.flatMap { $0.availability == .signedIn ? $0 : nil }
        Form {
            if let signedIn {
                person(signedIn, entitlement)
                places(signedIn, entitlement)
            } else {
                Section {
                    LabeledContent {
                        Text(verbatim: EditionWords.edition(entitlement.edition))
                            .accessibilityIdentifier("settings.account.edition")
                    } label: {
                        Text(SettingsItem.edition.title)
                        Text(verbatim: EditionWords.standing(entitlement))
                            .foregroundStyle(.primary)
                            .accessibilityIdentifier("settings.account.standing")
                    }
                }
                .settingsItem(.edition)
                if let status = account.status {
                    signInSection(status, entitlement)
                }
            }
            if let team = account.team {
                teamSection(team, signedIn: signedIn != nil)
            }
            if hasCoverage(entitlement, signedIn: signedIn != nil) {
                coverage(entitlement, signedIn: signedIn != nil)
            }
            Section {
                ForEach(account.features, id: \.feature) { row in
                    included(row.feature, row.isIncluded)
                }
            } header: {
                Text(SettingsItem.editionFeatures.title)
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(
                        "OSMates Free is for any use, at work too, with no limit on machines but Apple’s two macOS machines. It has snapshots, clones, shares, networks, the egress allowlist, agent sandboxes, templates, CI runners and Start at Login. Agents get the command line, MCP and every tool. Team gives Pro to each named seat.",
                        bundle: .module
                    )
                    .foregroundStyle(.primary)
                    .accessibilityIdentifier("settings.account.free")
                    ButtonRow {
                        Link(destination: OSMatesLink.plans.url) {
                            Text(verbatim: RecoveryAction.openPage(.plans).title())
                        }
                        .accessibilityIdentifier("settings.account.plans")
                        // The agreement covers only a build with the private package, which decides by its account.
                        if entitlement.basis == .account {
                            Link(destination: licenseAgreement) {
                                Text("License Agreement", bundle: .module)
                            }
                            .accessibilityIdentifier("settings.account.licenseAgreement")
                        }
                    }
                }
            }
            .settingsItem(.editionFeatures)
            if signedIn != nil {
                Section {
                    Button {
                        sheet = .signOut
                    } label: {
                        Text("Sign Out…", bundle: .module)
                    }
                    .disabled(account.isBusy)
                    .accessibilityIdentifier("settings.account.signOut")
                }
                .settingsItem(member: .signIn)
            }
        }
        .formStyle(.grouped)
    }

    // Who signed in, what that gives this Mac, and why when it gives nothing.
    private func person(_ status: AccountStatus, _ entitlement: Entitlement) -> some View {
        Section {
            HStack(spacing: 12) {
                Image(systemName: "person.crop.circle.fill")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    if let email = status.email {
                        Text(verbatim: email)
                            .font(.headline)
                            .accessibilityIdentifier("settings.account.email")
                    }
                    Text(verbatim: EditionWords.edition(entitlement.edition))
                        .accessibilityIdentifier("settings.account.edition")
                    if !status.teams.isEmpty {
                        Text(verbatim: AccountWords.seats(in: status.teams))
                    }
                    if entitlement.edition == .free {
                        Text(verbatim: EditionWords.standing(entitlement, signedIn: true))
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("settings.account.standing")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let page = status.manageURL {
                    Button {
                        openURL(page)
                    } label: {
                        Text("Manage…", bundle: .module)
                    }
                    .help(Text("Open the account’s page in your browser", bundle: .module))
                    .accessibilityIdentifier("settings.account.manage")
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("settings.account.signedIn")
        }
        .settingsItem(.edition)
    }

    // The account's places for Macs, when it was last asked, and until when this Mac keeps the plan without it.
    private func places(_ status: AccountStatus, _ entitlement: Entitlement) -> some View {
        Section {
            LabeledContent {
                HStack(alignment: .firstTextBaseline) {
                    if let inUse = AccountWords.macsInUse(status) {
                        Text(verbatim: inUse)
                    }
                    Button {
                        sheet = .macs
                    } label: {
                        Text("Macs…", bundle: .module)
                    }
                    .accessibilityIdentifier("settings.account.macs")
                }
            } label: {
                Text("Macs", bundle: .module)
                if let detail = AccountWords.thisMac(status, heldUntil: account.thisMacOfflineUntil) {
                    Text(verbatim: detail)
                        .foregroundStyle(.primary)
                        .accessibilityIdentifier("settings.account.thisMac")
                }
            }
            .accessibilityElement(children: .contain)
            LabeledContent {
                HStack(alignment: .firstTextBaseline) {
                    lastConfirmed(status)
                        .accessibilityIdentifier("settings.account.lastConfirmed")
                    if account.isBusy {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityLabel(Text("Waiting for the Account", bundle: .module))
                    } else {
                        Button {
                            Task { await account.refreshAccount() }
                        } label: {
                            Text("Check Now", bundle: .module)
                        }
                        .help(Text("Ask the account service now rather than at the next daily check", bundle: .module))
                        .accessibilityIdentifier("settings.account.checkNow")
                    }
                }
            } label: {
                Text("Last confirmed", bundle: .module)
            }
            .accessibilityElement(children: .contain)
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                let problem = status.problem(besides: entitlement)
                if problem != nil {
                    self.problem(status, entitlement)
                }
                // An unreachable service's problem says until when by itself.
                if let valid = entitlement.validThrough, entitlement.edition != .free, !Self.saysUntil(problem) {
                    Text(verbatim: EditionWords.keepsOffline(entitlement.edition, until: valid))
                        .accessibilityIdentifier("settings.account.validThrough")
                }
            }
            .foregroundStyle(.primary)
        }
        .settingsItem(.signIn)
    }

    @ViewBuilder private func problem(_ status: AccountStatus, _ entitlement: Entitlement) -> some View {
        if let problem = status.problem(besides: entitlement) {
            Warning(
                Text(
                    verbatim: AccountWords.problem(
                        problem, holdsUntil: entitlement.edition == .free ? nil : entitlement.validThrough))
            )
            .accessibilityIdentifier("settings.account.problem")
        }
    }

    private func signInSection(_ status: AccountStatus, _ entitlement: Entitlement) -> some View {
        Section {
            if status.availability == .notInThisBuild {
                Label {
                    Text(
                        "This copy has no account sign-in. The official app from osmates.com signs in.",
                        bundle: .module)
                } icon: {
                    Image(systemName: "info.circle")
                }
                .accessibilityIdentifier("settings.account.noSignIn")
            } else {
                signedOut(status)
            }
        } header: {
            Text(SettingsItem.signIn.title)
        } footer: {
            problem(status, entitlement)
                .foregroundStyle(.primary)
        }
        .settingsItem(.signIn)
    }

    // The team the organization's OrganizationTeam names, what it receives, and the report itself (ADR-0239 point 4).
    private func teamSection(_ view: TeamMacReportView, signedIn: Bool) -> some View {
        Section {
            LabeledContent {
                Button {
                    sheet = .teamReport
                } label: {
                    Text("Show Report…", bundle: .module)
                }
                .disabled(view.report == nil)
                .accessibilityIdentifier("settings.account.teamReport.show")
            } label: {
                Text(verbatim: TeamReportWords.title(view))
                    .accessibilityIdentifier("settings.account.teamReport.title")
                if TeamReportWords.isProblem(view) {
                    Warning(Text(verbatim: TeamReportWords.detail(view, signedIn: signedIn)))
                        .foregroundStyle(.primary)
                        .accessibilityIdentifier("settings.account.teamReport.detail")
                } else {
                    Text(verbatim: TeamReportWords.detail(view, signedIn: signedIn))
                        .foregroundStyle(.primary)
                        .accessibilityIdentifier("settings.account.teamReport.detail")
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("settings.account.teamReport")
            Text(verbatim: TeamReportWords.notice(view))
                .accessibilityIdentifier("settings.account.teamReport.notice")
        } footer: {
            ManagedFooter(identifier: "settings.account.teamReport")
        }
    }

    @ViewBuilder private func signedOut(_ status: AccountStatus) -> some View {
        LabeledContent {
            if account.isSigningIn {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel(Text("Waiting for the Sign-In", bundle: .module))
                    Button {
                        account.cancelSignIn()
                    } label: {
                        Text("Cancel", bundle: .module)
                    }
                    .accessibilityIdentifier("settings.account.cancelSignIn")
                }
            } else {
                Button {
                    Task { await account.signIn() }
                } label: {
                    Text("Sign In…", bundle: .module)
                }
                .disabled(account.isBusy)
                .accessibilityIdentifier("settings.account.signIn")
            }
        } label: {
            Text("Not signed in", bundle: .module)
            Text(verbatim: AccountWords.signedOut(activatedUntil: account.activatedUntil))
                .foregroundStyle(.primary)
                .accessibilityIdentifier("settings.account.signedOutDetail")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings.account.signedOut")
        ButtonRow(alignment: .trailing) {
            Button {
                sheet = .activate
            } label: {
                Text("Activate Without Internet…", bundle: .module)
            }
            .disabled(status.machineID == nil || account.isBusy || account.isSigningIn)
            .help(Text(verbatim: AccountWords.activateHelp(status)))
            .accessibilityIdentifier("settings.account.activate")
        }
    }

    private func lastConfirmed(_ status: AccountStatus) -> Text {
        if let date = status.lastConfirmed {
            Text(verbatim: Formats.moment(date))
        } else {
            Text("Not yet", bundle: .module)
        }
    }

    private static func saysUntil(_ problem: AccountProblem?) -> Bool {
        if case .unreachable? = problem { true } else { false }
    }

    // Signed in, the footer says until when this Mac keeps its plan.
    private func hasCoverage(_ entitlement: Entitlement, signedIn: Bool) -> Bool {
        entitlement.updatesThrough != nil || entitlement.updatesFrom != nil
            || (!signedIn && entitlement.validThrough != nil)
    }

    private func coverage(_ entitlement: Entitlement, signedIn: Bool) -> some View {
        Section {
            if let through = entitlement.updatesThrough {
                LabeledContent {
                    Text(verbatim: EditionWords.day(through))
                        .accessibilityIdentifier("settings.account.updatesThrough")
                } label: {
                    Text("Pro updates through", bundle: .module)
                    Text(
                        "Pro stays, for good, on every release dated up to the end of your first year of updates and within each later one. A later release runs as Free unless you renew before it comes out.",
                        bundle: .module
                    )
                    .foregroundStyle(.primary)
                }
                ForEach(Array(entitlement.lateRenewals.enumerated()), id: \.offset) { index, late in
                    LabeledContent {
                        Text(verbatim: EditionWords.day(late.renewed))
                            .accessibilityIdentifier("settings.account.renewedLate.\(index)")
                    } label: {
                        Text("Renewed late", bundle: .module)
                        Text(
                            "A release dated between the end of the year before, \(EditionWords.day(late.ended)), and this day runs as Free. Renewing doesn’t change that.",
                            bundle: .module
                        )
                        .foregroundStyle(.primary)
                    }
                }
            } else if let release = entitlement.updatesFromName {
                LabeledContent {
                    Text(verbatim: EditionWords.updatesFrom(release))
                        .accessibilityIdentifier("settings.account.updatesFrom")
                } label: {
                    Text("Pro updates", bundle: .module)
                    Text(verbatim: EditionWords.updatesFromDetail(release))
                        .foregroundStyle(.primary)
                        .accessibilityIdentifier("settings.account.updatesFromDetail")
                }
            }
            if !signedIn, let valid = entitlement.validThrough {
                LabeledContent {
                    Text(verbatim: EditionWords.day(valid))
                        .accessibilityIdentifier("settings.account.validThrough")
                } label: {
                    Text("Confirmed through", bundle: .module)
                    Text(verbatim: AccountWords.confirmedThrough(activated: account.activatedUntil != nil))
                        .foregroundStyle(.primary)
                }
            }
        } header: {
            Text(SettingsItem.coverage.title)
        }
        .settingsItem(.coverage)
    }

    private func included(_ feature: EditionFeature, _ isIncluded: Bool) -> some View {
        Label {
            Text(verbatim: EditionWords.feature(feature))
        } icon: {
            Image(systemName: isIncluded ? "checkmark" : "minus")
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(
            isIncluded ? Text("Included", bundle: .module) : Text("Not included", bundle: .module)
        )
        .accessibilityIdentifier("settings.account.feature.\(feature.rawValue)")
    }
}

extension View {
    // A step of the pane or of one of its sheets that failed, presented by whichever is on top.
    func accountFailure(_ account: AccountModel, isActive: Bool = true) -> some View {
        modifier(AccountFailureAlert(account: account, isActive: isActive))
    }
}

private struct AccountFailureAlert: ViewModifier {
    let account: AccountModel
    let isActive: Bool
    @Environment(\.openURL) private var openURL

    func body(content: Content) -> some View {
        content.alert(
            isPresented: Binding(
                get: { isActive && account.failure != nil }, set: { if !$0 { account.failure = nil } }),
            error: account.failure.map {
                RecoverableFailure(title: AccountWords.failure($0.action), error: $0.error, performing: [.openPage])
            }
        ) { failure in
            Button(role: .cancel) {
            } label: {
                Text("OK", bundle: .module)
            }
            .keyboardShortcut(.defaultAction)
            ForEach(failure.actions, id: \.self) { action in
                Button(action.title()) {
                    if case .openPage(let link) = action {
                        openURL(link.url)
                    }
                }
            }
        } message: { failure in
            Text(verbatim: failure.shownSuggestion)
        }
    }
}
