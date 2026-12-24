import OSMatesMobileDomain
import OSMatesMobilePresentation
import SwiftUI
import WatchKit

// All of a question before its answers, which come at the end of it.
struct WatchQuestionView: View {
    let reference: QuestionReference
    @Environment(WatchAppModel.self) private var app

    var body: some View {
        if let question = app.library.questions.question(reference) {
            // An earlier answer or the clock changes the question, never what an Allow of it gives.
            WatchQuestionBody(question: question, questions: app.library.questions).id(question.token)
        } else if app.library.phase == .loading || app.library.mac(reference.macID)?.questionsAreUnread == true {
            ProgressView()
        } else {
            ContentUnavailableView(
                "Question Not Found", systemImage: "questionmark.square.dashed",
                description: Text("It isn’t on your Mac anymore."))
        }
    }
}

private struct WatchQuestionBody: View {
    let question: AgentQuestion
    let questions: QuestionsModel
    @Environment(\.isLuminanceReduced) private var isDimmed

    private var status: QuestionsModel.Status { questions.status(of: question) }
    private var macName: String { questions.macName(of: question) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if status != .waiting {
                    Label {
                        Text(verbatim: status.shortText)
                    } icon: {
                        Image(systemName: status.symbol)
                    }
                }
                Text(verbatim: question.title).font(.headline).accessibilityAddTraits(.isHeader)
                Text(verbatim: question.summary)
                ForEach(QuestionPart.all(of: question)) { WatchPart(part: $0) }
                WatchPart(part: QuestionPart(String(localized: "Agent"), askerText))
                WatchPart(part: QuestionPart(String(localized: "Mac"), macName))
                if let machine = question.machineName {
                    WatchPart(part: QuestionPart(String(localized: "Machine"), machine))
                }
                if status == .waiting, let left = questions.timeLeft(of: question) {
                    // Seconds aren't drawn while the screen is dimmed.
                    if isDimmed {
                        WatchPart(
                            part: QuestionPart(
                                String(localized: "Answer Until"),
                                question.expiresAt.formatted(date: .omitted, time: .shortened)))
                    } else {
                        VStack(alignment: .leading) {
                            Text("Time Left").font(.footnote).foregroundStyle(.secondary)
                            Text(timerInterval: left).monospacedDigit()
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                if let failure = questions.failure(of: question), failure != .gone {
                    Label {
                        Text(verbatim: failure.text(mac: macName))
                    } icon: {
                        Image(systemName: "exclamationmark.triangle")
                    }
                }
                WatchAnswers(question: question, status: status) { answer in give(answer) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .scenePadding(.horizontal)
        }
        // Behind Always On and on somebody else's glance there is only that something waits.
        .privacySensitive()
        .navigationTitle("Question")
        .onChange(of: status) { _, new in
            guard new != .waiting else { return }
            AccessibilityNotification.Announcement(new.shortText).post()
            if case .ended = new { WKInterfaceDevice.current().play(.success) }
        }
    }

    private var askerText: String {
        ([
            question.asker.name, question.asker.identityText,
            question.asker.reportedName.map {
                String(localized: "Calls itself “\($0)”")
            }, question.asker.device,
        ].compactMap(\.self)).joined(separator: "\n")
    }

    private func give(_ answer: QuestionAnswer) {
        Task {
            guard await !questions.answer(answer, to: question, reason: ""),
                let failure = questions.failure(of: question)
            else { return }
            WKInterfaceDevice.current().play(.failure)
            AccessibilityNotification.Announcement(failure.text(mac: macName)).post()
        }
    }
}

private struct WatchAnswers: View {
    let question: AgentQuestion
    let status: QuestionsModel.Status
    let give: (QuestionAnswer) -> Void

    var body: some View {
        switch status {
        case .waiting, .sending:
            VStack(alignment: .leading, spacing: 8) {
                // First, so that a double tap of the fingers never allows anything.
                button("Don’t Allow", .deny).handGestureShortcut(.primaryAction)
                if question.canBeAllowedHere, let allow = question.quickAllow {
                    button("Allow", allow)
                    if let duration = question.durations.first(where: { $0.id == allow.duration }) {
                        Text("Allows it for: \(duration.title)").font(.footnote).foregroundStyle(.secondary)
                    }
                } else {
                    Text("To allow this, answer on your iPhone or Mac.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(status != .waiting)
        default: EmptyView()
        }
    }

    private func button(_ title: LocalizedStringKey, _ answer: QuestionAnswer) -> some View {
        Button {
            give(answer)
        } label: {
            if status == .sending(answer) {
                ProgressView().accessibilityLabel("Sending your answer…")
            } else {
                Text(title)
            }
        }
        .buttonStyle(.bordered)
    }
}

private struct WatchPart: View {
    let part: QuestionPart

    var body: some View {
        VStack(alignment: .leading) {
            Text(verbatim: part.label).font(.footnote).foregroundStyle(.secondary)
            Text(verbatim: part.text)
        }
        .accessibilityElement(children: .combine)
    }
}

struct QuestionPart: Hashable, Identifiable {
    var label: String
    var text: String

    init(_ label: String, _ text: String) {
        self.label = label
        self.text = text
    }

    var id: Self { self }

    // What an Allow gives, one part each.
    static func all(of question: AgentQuestion) -> [QuestionPart] {
        switch question.subject {
        case .useMachine(let access), .createMachines(let access):
            var parts = [QuestionPart(String(localized: "What It Can Do"), access.needed.map(\.title))]
            if let name = access.administrator { parts.append(.init(String(localized: "Administrator"), name)) }
            return parts.filter { !$0.text.isEmpty } + folders(access.folders)
        case .useAgain(let restored):
            return restored.flatMap { machine in
                [
                    QuestionPart(
                        machine.machineName ?? String(localized: "What It Can Do"),
                        machine.scopes.map(\.title) + [machine.duration].compactMap(\.self))
                ] + folders(machine.folders)
            }
        case .copyFile(let copy):
            let (mac, machine) = (copy.macPath, copy.guestPath)
            return switch copy.isToMac {
            case true?:
                [
                    .init(String(localized: "From the Machine"), machine), .init(String(localized: "To the Mac"), mac),
                ]
            case false?:
                [
                    .init(String(localized: "From the Mac"), mac), .init(String(localized: "To the Machine"), machine),
                ]
            case nil:
                [
                    .init(String(localized: "On the Mac"), mac), .init(String(localized: "In the Machine"), machine),
                ]
            }
        case .readFile(let path, let purpose):
            return [.init(String(localized: "On the Mac"), [path, purpose].filter { !$0.isEmpty })]
        case .deleteMachine(let count):
            return [
                .init(String(localized: "Snapshots"), count.formatted()),
                .init(String(localized: "Delete Machine"), String(localized: "This can’t be undone.")),
            ]
        case .forwardPorts(let forwards):
            return forwards.flatMap { forward in
                [
                    QuestionPart(String(localized: "On the Mac"), "\(forward.transport) \(forward.macPort)"),
                    QuestionPart(
                        String(localized: "In the Machine"),
                        [forward.guestAddress, String(forward.guestPort)].compactMap(\.self).joined(separator: " ")),
                ]
            }
        case .reachAddress(let destination):
            let port = [destination.transport, destination.ports].compactMap(\.self).joined(separator: " ")
            return [
                .init(String(localized: "Address"), [destination.address, port].filter { !$0.isEmpty }),
                destination.reason.map { .init(String(localized: "The Agent’s Reason"), $0) },
            ].compactMap(\.self)
        case .other: return []
        }
    }

    private init(_ label: String, _ lines: [String]) { self.init(label, lines.joined(separator: "\n")) }

    private static func folders(_ folders: [SharedFolder]) -> [QuestionPart] {
        folders.map {
            .init($0.isReadOnly ? String(localized: "Read Only") : String(localized: "Read and Write"), $0.path)
        }
    }
}

extension MacSnapshot {
    fileprivate var questionsAreUnread: Bool { !isCurrent && state.failure == nil }
}
