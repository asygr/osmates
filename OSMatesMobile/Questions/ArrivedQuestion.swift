import OSMatesMobileDomain
import OSMatesMobilePresentation
import SwiftUI

// A question that came while the person looks at a machine: a small label, and the page only once they tap it.
struct ArrivedQuestionView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var opened: OpenedQuestion?

    private struct OpenedQuestion: Identifiable { var id: QuestionReference }

    var body: some View {
        let questions = app.library.questions
        ZStack {
            if let question = questions.arrived { label(question, questions) }
        }
        .animation(.default, value: questions.arrived)
        .onChange(of: questions.arrived) {
            guard let question = questions.arrived else { return }
            AccessibilityNotification.Announcement(question.titleText).post()
        }
        .sheet(item: $opened) { question in
            NavigationStack {
                QuestionPage(reference: question.id)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close", systemImage: "xmark", role: .close) { opened = nil }
                                .keyboardShortcut(.cancelAction)
                        }
                    }
            }
            .environment(app)
        }
    }

    private func label(_ question: AgentQuestion, _ questions: QuestionsModel) -> some View {
        HStack {
            Button {
                questions.arrived = nil
                opened = OpenedQuestion(id: question.reference)
            } label: {
                Label {
                    Text("“\(question.asker.name)” asks for your permission")
                } icon: {
                    Image(systemName: AppTab.questions.symbol)
                }
            }
            // Around several lines a capsule is an oval.
            .buttonBorderShape(typeSize.isAccessibilitySize ? .roundedRectangle : .capsule)
            Button("Hide This Question", systemImage: "xmark") { questions.arrived = nil }
                .labelStyle(.iconOnly)
                .buttonBorderShape(.circle)
        }
        .buttonStyle(.glass)
        .controlSize(.large)
        // Larger, it would cover the machine's picture. The page behind it has every size.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .transition(.opacity)
    }
}
