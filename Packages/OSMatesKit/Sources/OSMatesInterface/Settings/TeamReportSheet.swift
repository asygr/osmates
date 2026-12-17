import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// Show Report: the report to the team as the bytes that go, sorted keys and all (ADR-0239 point 4).
struct TeamReportSheet: View {
    @Environment(AccountModel.self) private var account
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetPage {
            if let view = account.team, let text {
                PageTitle(
                    title: TeamReportWords.reportTitle(view), lead: TeamReportWords.reportKind(view), font: .title2
                )
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("settings.account.teamReport.kind")
                Text(verbatim: text)
                    .monospaced()
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings.account.teamReport.text")
            } else {
                PageTitle(
                    title: String(localized: "No Report", bundle: .module),
                    lead: String(
                        localized: "osmatesd couldn’t make the report to your team now.", bundle: .module),
                    font: .title2)
            }
        } buttons: {
            Button {
                if let text { copyToPasteboard(text) }
            } label: {
                Text("Copy", bundle: .module)
            }
            .disabled(text == nil)
            .accessibilityIdentifier("settings.account.teamReport.copy")
            Button {
                dismiss()
            } label: {
                Text("Done", bundle: .module)
            }
            .buttonStyle(.glassProminent)
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("settings.account.teamReport.done")
        }
        .onExitCommand { dismiss() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings.account.teamReportSheet")
    }

    private var text: String? {
        guard let report = account.team?.report, let data = try? report.encoded() else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}
