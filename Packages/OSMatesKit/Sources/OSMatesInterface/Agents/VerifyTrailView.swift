import OSMatesApplication
import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// Activity's Verify Trail…: osmatesd checks every record of the trail, the chain between them and the heads it logged,
// and names the file and line of each problem. A copy kept elsewhere stays the command line's: reading Time Machine's
// needs Full Disk Access (ADR-0098 point 11).
public struct VerifyTrailView: View {
    private let model: ActivityModel
    private let done: @MainActor () -> Void

    public init(model: ActivityModel, done: @escaping @MainActor () -> Void) {
        self.model = model
        self.done = done
    }

    public var body: some View {
        SheetPage {
            content
        } buttons: {
            if case .failed? = model.verification {
                Button {
                    Task { await model.verify() }
                } label: {
                    Text("Try Again", bundle: .module)
                }
                .accessibilityIdentifier("agents.verify.tryAgain")
            }
            Button(action: done) {
                Text("Done", bundle: .module)
            }
            .buttonStyle(.glassProminent)
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("agents.verify.done")
        }
        .onExitCommand(perform: done)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agents.verify")
        .task { await model.verify() }
        .onDisappear { model.endVerification() }
    }

    @ViewBuilder private var content: some View {
        switch model.verification {
        case .checking?, nil:
            PageTitle(title: String(localized: "Checking the Trail", bundle: .module))
            ProgressView {
                Text("Checking every record of the trail…", bundle: .module)
            }
            .progressViewStyle(.linear)
            .accessibilityIdentifier("agents.verify.checking")
        case .failed(let error)?:
            PageTitle(
                title: String(localized: "The Trail Can’t Be Checked", bundle: .module),
                lead: Explanation(error).shown.description)
        case .done(let verification)?:
            VerificationResult(verification: verification)
        }
    }
}

private struct VerificationResult: View {
    let verification: AuditVerification

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            title
            Form {
                row(Text("Files", bundle: .module), verification.files.formatted())
                row(Text("Records", bundle: .module), ActivityWords.checkedRecords(verification))
                if let span = ActivityWords.checkedSpan(verification) {
                    row(Text("Span", bundle: .module), span)
                }
                row(Text("Heads Matched", bundle: .module), ActivityWords.matchedHeads(verification))
            }
            .formStyle(.columns)
            section(String(localized: "Problems", bundle: .module), verification.problems.map(\.description)) {
                ProblemLabel($0, severity: .warning)
            }
            section(
                String(localized: "Records Not Written", bundle: .module), verification.gaps.map(ActivityWords.gap))
            section(
                String(localized: "Removed by Retention", bundle: .module),
                verification.prunes.map(ActivityWords.prune))
            section(String(localized: "Notes", bundle: .module), verification.notes)
            Text(
                "The command line can also check a copy of the trail kept elsewhere, such as in Time Machine.",
                bundle: .module
            )
            .foregroundStyle(.secondary)
        }
        .textSelection(.enabled)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agents.verify.result")
    }

    @ViewBuilder private var title: some View {
        if verification.problems.isEmpty {
            PageTitle(title: String(localized: "No Problem Found", bundle: .module))
                .accessibilityIdentifier("agents.verify.noProblem")
        } else {
            PageTitle(title: ActivityWords.problemsFound(verification.problems.count))
                .accessibilityIdentifier("agents.verify.problemsFound")
        }
    }

    private func row(_ title: Text, _ value: String) -> some View {
        LabeledContent {
            Text(verbatim: value)
        } label: {
            title
        }
    }

    @ViewBuilder private func section(
        _ title: String, _ lines: [String], @ViewBuilder line: @escaping (String) -> some View = { Text(verbatim: $0) }
    ) -> some View {
        if !lines.isEmpty {
            PageSection(title) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, text in
                    line(text)
                }
            }
        }
    }
}
