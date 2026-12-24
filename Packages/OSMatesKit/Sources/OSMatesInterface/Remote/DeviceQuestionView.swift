import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// An iPhone, iPad or Mac that asks for this Mac: its name, the six digits it shows too, and where it asks from. A paired one
// that asks to replace its keys has no digits. Don't Allow takes Escape and nothing takes Return.
public struct DeviceQuestionView: View {
    private let question: PairedDevicesModel.Question
    private let isWindow: Bool
    // Of the last answer to it.
    private let failure: (any Error)?
    private let answer: @MainActor (Bool) async -> Void
    @State private var isAnswering = false

    public init(
        _ question: PairedDevicesModel.Question, isWindow: Bool = true, failure: (any Error)? = nil,
        answer: @escaping @MainActor (Bool) async -> Void
    ) {
        self.question = question
        self.isWindow = isWindow
        self.failure = failure
        self.answer = answer
    }

    public static func title(of question: PairedDevicesModel.Question) -> String {
        question.digits == nil
            ? String(localized: "Let “\(question.name)” use new keys?", bundle: .module)
            : String(localized: "Allow “\(question.name)” to use this Mac?", bundle: .module)
    }

    public var body: some View {
        SheetPage(width: SheetWidth.narrow, isWindow: isWindow) {
            SymbolTitle(symbol: DeviceWords.symbol(question.kind), title: Self.title(of: question), lead: lead)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("deviceQuestion.title")
            if let digits = question.digits {
                Text(verbatim: DeviceWords.grouped(digits))
                    .font(.largeTitle.monospacedDigit())
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel(Text("Number", bundle: .module))
                    .accessibilityValue(Text(verbatim: digits.map(String.init).joined(separator: " ")))
                    .accessibilityIdentifier("deviceQuestion.digits")
            }
            Form {
                LabeledContent {
                    Text(verbatim: DeviceWords.kind(question.kind))
                } label: {
                    Text("Device", bundle: .module)
                }
                LabeledContent {
                    Text(verbatim: question.address)
                        .textSelection(.enabled)
                } label: {
                    Text("Asks from", bundle: .module)
                }
            }
            .dialogForm()
            FormDetail(
                String(
                    localized:
                        "Once allowed, it sees this Mac’s machines, uses them and answers agents’ questions, until you remove it in Settings > Remote.",
                    bundle: .module))
            if let failure {
                ExplanationView(Explanation(failure))
                    .accessibilityIdentifier("deviceQuestion.failure")
            }
        } buttons: {
            // Two equal buttons: neither answer is the easy one.
            Group {
                Button(String(localized: "Don’t Allow", bundle: .module), role: .cancel) { send(false) }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("deviceQuestion.deny")
                Button(String(localized: "Allow", bundle: .module)) { send(true) }
                    .accessibilityIdentifier("deviceQuestion.allow")
            }
            .disabled(isAnswering)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("deviceQuestion.window")
    }

    private var lead: String {
        question.digits == nil
            ? String(
                localized:
                    "It’s paired with this Mac and made new keys, as after its passcode changed. Choose Don’t Allow if you aren’t using it now.",
                bundle: .module)
            : String(
                localized: "Allow it only if it shows this number. Otherwise choose Don’t Allow.", bundle: .module)
    }

    private func send(_ allow: Bool) {
        isAnswering = true
        Task {
            await answer(allow)
            isAnswering = false
        }
    }
}
