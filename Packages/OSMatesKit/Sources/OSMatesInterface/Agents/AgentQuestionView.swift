import OSMatesApplication
import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// One question in OSMates' own words: nothing a model wrote shows but paths and an egress request's reason, escaped.
// Don't Allow takes Escape and nothing takes Return, so a habit never allows; closing the window answers nothing
// (ADR-0077 point 7, ADR-0155 point 11). The window is as tall as the question (ADR-0259).
public struct AgentQuestionView: View {
    private let waiting: WaitingQuestion
    private let others: Int
    // Why Don't Allow from the question's notification was not taken, until this window answers.
    private let refusal: Explanation?
    private let answer: @MainActor (ApprovalAnswer) async throws -> Void
    @State private var choices: ApprovalChoices
    @State private var showsMore = false
    @State private var isAnswering = false
    @State private var failure: Explanation?

    public init(
        _ waiting: WaitingQuestion, others: Int, refusal: Explanation? = nil,
        answer: @escaping @MainActor (ApprovalAnswer) async throws -> Void
    ) {
        self.waiting = waiting
        self.others = others
        self.refusal = refusal
        self.answer = answer
        _choices = State(initialValue: ApprovalChoices(for: waiting.question))
    }

    public static func title(of waiting: WaitingQuestion) -> String {
        AgentWords.question(waiting.question.subject, client: waiting.question.client)
    }

    private var question: ApprovalRequest { waiting.question }

    public var body: some View {
        SheetPage(isWindow: true) {
            header
            details
        } notice: {
            if let failure = failure ?? refusal {
                ExplanationView(failure)
                    .accessibilityIdentifier("question.failure")
            }
        } leading: {
            if others > 0 {
                Text(verbatim: AgentWords.moreWaiting(others))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("question.waiting")
            }
        } buttons: {
            // Two equal buttons: neither answer is the easy one.
            Group {
                Button(String(localized: "Don’t Allow", bundle: .module), role: .cancel) { send(.deny) }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("question.deny")
                Button(allowTitle, role: isDeletion ? .destructive : nil) { send(choices.answer(to: question)) }
                    .disabled(!choices.canAllow(question))
                    .accessibilityIdentifier("question.allow")
            }
            .disabled(isAnswering)
        }
        // Scopes that join the question while it shows come ticked.
        .onChange(of: question.subject) { earlier, subject in
            choices.join(subject, after: earlier)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("question.window")
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            ClientIcon(executable: question.client.executable, size: ClientIcon.inHeading)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: AgentWords.heading(question.subject, client: question.client))
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("question.title")
                Group {
                    if let mac = waiting.macName {
                        Text(verbatim: AgentWords.onMac(mac))
                            .accessibilityIdentifier("question.mac")
                    }
                    if let signer = question.client.signer {
                        Text(verbatim: AgentWords.signed(by: signer))
                            .textSelection(.enabled)
                    }
                    if let claim = question.claim {
                        Text(verbatim: AgentWords.claim(claim))
                    }
                }
                .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var details: some View {
        switch question.subject {
        case .grant(let grant):
            scopes(grant)
            if !grant.shares.isEmpty {
                shares(grant.shares)
            }
            durations
        case .copy(let copy):
            paths(copy)
            if let folder = copy.folder {
                copies(of: copy, in: folder)
                if choices.folder != nil {
                    durations
                }
            }
        case .hostFile(let path, _):
            Text(
                "It asks to install a machine from \(AgentWords.macPath(path)). The machine gets what the file holds.",
                bundle: .module
            )
            .textSelection(.enabled)
        case .deleteMachine(_, let name, let snapshots):
            Text(
                verbatim: snapshots == 0
                    ? String(localized: "“\(name)” and its disk are deleted. This cannot be undone.", bundle: .module)
                    : String(
                        localized:
                            "“\(name)”, its disk and its \(snapshots) snapshots are deleted. This cannot be undone.",
                        bundle: .module))
        case .useAgain(_, let name):
            Text(
                "Its session on “\(name)” was ended. It can use “\(name)” as before once you allow it.",
                bundle: .module)
        case .forward(let forward):
            VStack(alignment: .leading, spacing: 6) {
                ForEach(forward.forwards, id: \.self) { port in
                    Text(verbatim: AgentWords.forward(port))
                        .textSelection(.enabled)
                }
            }
            Label {
                Text(
                    "Programs on this Mac that trust localhost, such as browsers and sign-in redirects, reach what the machine serves there. Only this Mac reaches these ports.",
                    bundle: .module)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .symbolRenderingMode(.multicolor)
            }
        case .egress(let egress):
            destination(egress)
        }
    }

    // What it needs now comes ticked; the rest of what can be allowed at once waits behind Allow More, which says how
    // much of it is on.
    private func scopes(_ grant: GrantQuestion) -> some View {
        let needed = AgentScope.allCases.filter(grant.needed.contains)
        let more = AgentScope.allCases.filter(grant.offered.subtracting(grant.needed).contains)
        return VStack(alignment: .leading, spacing: 12) {
            Text("It asks to", bundle: .module)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            ScopeToggles(offered: needed, administrator: grant.administrator, scopes: $choices.scopes)
            if !more.isEmpty {
                DisclosureGroup(isExpanded: $showsMore) {
                    ScopeToggles(offered: more, administrator: grant.administrator, scopes: $choices.scopes)
                        .padding(.top, 12)
                } label: {
                    Text(verbatim: AgentWords.allowMore(count: choices.scopes.intersection(more).count))
                }
                .accessibilityIdentifier("question.more")
            }
        }
    }

    private func shares(_ shares: [SharedFolder]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Shared folders", bundle: .module)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            ForEach(shares, id: \.name) { share in
                Label {
                    Text(verbatim: AgentWords.share(share))
                } icon: {
                    Image(systemName: "folder")
                }
            }
            Text("Undo Agent Session does not restore what it changes in them.", bundle: .module)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private func paths(_ copy: CopyQuestion) -> some View {
        Grid(alignment: .leadingFirstTextBaseline, verticalSpacing: 6) {
            switch copy.direction {
            case .toGuest:
                row(String(localized: "From this Mac", bundle: .module), AgentWords.macPath(copy.hostPath))
                row(
                    String(localized: "To “\(copy.machineName)”", bundle: .module), AgentWords.guestPath(copy.guestPath)
                )
            case .toMac:
                row(
                    String(localized: "From “\(copy.machineName)”", bundle: .module),
                    AgentWords.guestPath(copy.guestPath))
                row(String(localized: "To this Mac", bundle: .module), AgentWords.macPath(copy.hostPath))
            }
        }
    }

    @ViewBuilder private func copies(of copy: CopyQuestion, in folder: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker(selection: $choices.folder) {
                Text("This copy", bundle: .module).tag(String?.none)
                Text(verbatim: AgentWords.copies(copy.direction, in: folder)).tag(String?.some(folder))
            } label: {
                Text("Allow", bundle: .module)
            }
            .pickerStyle(.segmented)
            .controlSize(.large)
            .fixedSize()
            .accessibilityIdentifier("question.folder")
            if choices.folder != nil {
                Text(verbatim: AgentWords.copiesDetail(copy.direction, in: folder))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // The reason is the model's own words, shown escaped and named as what the agent says (ADR-0242).
    @ViewBuilder private func destination(_ egress: EgressQuestion) -> some View {
        Grid(alignment: .leadingFirstTextBaseline, verticalSpacing: 6) {
            GridRow {
                Text("Destination", bundle: .module)
                    .foregroundStyle(.secondary)
                    .gridColumnAlignment(.trailing)
                Text(verbatim: egress.rule.description)
                    .monospaced()
                    .textSelection(.enabled)
            }
            row(String(localized: "The agent says", bundle: .module), egress.shownReason)
        }
        Text(
            "Allow adds the destination to the machine’s allowed destinations, which you can remove in its Network settings. The agent can’t add one itself.",
            bundle: .module
        )
        .font(.callout)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(verbatim: label)
                .foregroundStyle(.secondary)
                .gridColumnAlignment(.trailing)
            Text(verbatim: value)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var durations: some View {
        if !question.durations.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                GrantDurationPicker(
                    durations: question.durations, duration: $choices.duration, identifier: "question.duration")
                if let limit = AgentWords.limit(question.client.kind) {
                    Text(verbatim: limit)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var allowTitle: String {
        isDeletion ? String(localized: "Delete", bundle: .module) : String(localized: "Allow", bundle: .module)
    }

    private var isDeletion: Bool {
        if case .deleteMachine = question.subject { return true }
        return false
    }

    private func send(_ answer: ApprovalAnswer) {
        isAnswering = true
        failure = nil
        Task {
            do {
                try await self.answer(answer)
            } catch {
                failure = Explanation(error)
            }
            isAnswering = false
        }
    }
}
