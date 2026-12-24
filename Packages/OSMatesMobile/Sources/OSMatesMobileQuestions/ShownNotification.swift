import OSMatesMobileDomain
import OSMatesRemoteProtocol
import UserNotifications

// One in Notification Center, and what it is about, to find those that are over.
struct ShownNotification: Hashable, Sendable {
    var id: String
    // A question the person can still answer. Anything else is only news.
    var isQuestion: Bool
    // Nil when nobody could open what it was made of.
    var macID: String?
    var questionID: String?

    init(id: String, content: UNNotificationContent) {
        self.id = id
        isQuestion =
            switch QuestionCategory(rawValue: content.categoryIdentifier) {
            case .quick, .careful, .deletion: true
            case .unread, .closed, nil: false
            }
        if let reference = QuestionNotification.reference(in: content) {
            (macID, questionID) = (reference.macID, reference.questionID)
        } else if let name = QuestionNotification.recordName(in: content.userInfo) {
            questionID = QuestionRecordName.questionClosed(by: name) ?? name
        }
    }

    // A record's name has no Mac, and a question's ID is one Mac's alone.
    func isAbout(_ question: QuestionReference) -> Bool {
        questionID == question.questionID && (macID == nil || macID == question.macID)
    }

    // Whether the Mac's list of questions says more.
    func isOutdated(by questions: [AgentQuestion], of mac: String) -> Bool {
        guard macID == mac else { return questions.contains { $0.closing != nil && isAbout($0.reference) } }
        return !isQuestion || !questions.contains { $0.id == questionID && $0.closing == nil }
    }
}
