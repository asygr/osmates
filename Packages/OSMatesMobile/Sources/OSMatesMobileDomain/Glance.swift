import Foundation

// What a widget and a complication show. Anybody who sees the screen may see it, so it has no question's text.
public struct Glance: Hashable, Sendable, Codable {
    public struct Machine: Hashable, Sendable, Codable, Identifiable {
        public var id: String
        public var name: String
        public var state: MachineState
        // The one that uses it.
        public var agent: String?

        public init(id: String, name: String, state: MachineState, agent: String? = nil) {
            self.id = id
            self.name = name
            self.state = state
            self.agent = agent
        }
    }

    public struct Mac: Hashable, Sendable, Codable, Identifiable {
        // What an agent does is over sooner than a machine is off.
        public static let agentLifetime: TimeInterval = 15 * 60

        public var id: String
        public var name: String
        // Nil until the first read.
        public var readAt: Date?
        public var machines: [Machine]

        public init(id: String, name: String, readAt: Date?, machines: [Machine]) {
            self.id = id
            self.name = name
            self.readAt = readAt
            self.machines = machines
        }

        public func isFresh(at now: Date) -> Bool {
            readAt.map { now.timeIntervalSince($0) < Self.agentLifetime } ?? false
        }

        // Those on first, and without what an agent did when that was too long ago to say.
        public func machines(at now: Date) -> [Machine] {
            let isFresh = isFresh(at: now)
            let shown = machines.map { machine in
                var machine = machine
                if !isFresh { machine.agent = nil }
                return machine
            }
            return shown.filter(\.state.isOn) + shown.filter { !$0.state.isOn }
        }
    }

    public struct Question: Hashable, Sendable, Codable, Identifiable {
        public var id: QuestionReference
        public var agent: String
        public var machineName: String?
        public var expiresAt: Date

        public init(id: QuestionReference, agent: String, machineName: String?, expiresAt: Date) {
            self.id = id
            self.agent = agent
            self.machineName = machineName
            self.expiresAt = expiresAt
        }
    }

    public var macs: [Mac]
    public var questions: [Question]

    public init(macs: [Mac] = [], questions: [Question] = []) {
        self.macs = macs
        self.questions = questions
    }

    // The one that ends first is first.
    public func waiting(at now: Date) -> [Question] {
        questions.filter { now < $0.expiresAt }.sorted { $0.expiresAt < $1.expiresAt }
    }

    // When what is shown changes with nobody writing anything new.
    public func changes(after now: Date) -> [Date] {
        let ends = questions.map(\.expiresAt) + macs.compactMap { $0.readAt?.addingTimeInterval(Mac.agentLifetime) }
        return Set(ends.filter { $0 > now }).sorted()
    }

    // The oldest news of the Macs shown.
    public var readAt: Date? { macs.compactMap(\.readAt).min() }
}

extension Glance.Question {
    public init(_ question: AgentQuestion) {
        self.init(
            id: question.reference, agent: question.asker.name, machineName: question.machineName,
            expiresAt: question.expiresAt)
    }
}

// Where a widget leads. Only the system hands one to the app: its scheme is registered nowhere.
public enum GlanceLink: Hashable, Sendable {
    case machines, questions
    case machine(MachineReference)
    case question(QuestionReference)

    private static let scheme = "osmates-widget"

    public var url: URL? {
        var parts = URLComponents()
        parts.scheme = Self.scheme
        func name(_ mac: String, _ id: String) {
            parts.queryItems = [URLQueryItem(name: "mac", value: mac), URLQueryItem(name: "id", value: id)]
        }
        switch self {
        case .machines: parts.host = "machines"
        case .questions: parts.host = "questions"
        case .machine(let machine):
            parts.host = "machine"
            name(machine.macID, machine.machineID)
        case .question(let question):
            parts.host = "question"
            name(question.macID, question.questionID)
        }
        return parts.url
    }

    public init?(_ url: URL) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), parts.scheme == Self.scheme else {
            return nil
        }
        func value(_ name: String) -> String? { parts.queryItems?.first { $0.name == name }?.value }
        switch (parts.host, value("mac"), value("id")) {
        case ("machines", _, _): self = .machines
        case ("questions", _, _): self = .questions
        case ("machine", let mac?, let id?): self = .machine(MachineReference(macID: mac, machineID: id))
        case ("question", let mac?, let id?): self = .question(QuestionReference(macID: mac, questionID: id))
        default: return nil
        }
    }
}
