import AppIntents
import OSMatesMobileDevice
import OSMatesMobileDomain
import WidgetKit

struct GlanceEntry: TimelineEntry {
    enum Content: Hashable {
        // Nothing was written yet, or this build has no place to share it.
        case never
        case glance(Glance)
    }

    var date: Date
    var content: Content
    // The one a person chose, or nil for all.
    var macID: String?

    var glance: Glance? { if case .glance(let glance) = content { glance } else { nil } }
    var macs: [Glance.Mac] { (glance?.macs ?? []).filter { macID == nil || $0.id == macID } }
    var questions: [Glance.Question] { glance?.waiting(at: date) ?? [] }
    var questionsReadAt: Date? { glance?.readAt }
    var machinesReadAt: Date? { macs.compactMap(\.readAt).min() }

    static func current(macID: String? = nil) async -> GlanceEntry {
        let features = BuildFeatures.current
        guard features.appGroup != nil, let folder = try? features.folder(),
            let glance = try? await GlanceFile(folder: folder).load(), glance != Glance()
        else { return GlanceEntry(date: .now, content: .never, macID: macID) }
        return GlanceEntry(date: .now, content: .glance(glance), macID: macID)
    }

    // One for each moment something shown is over. The app asks for a new timeline when it has news.
    var timeline: Timeline<GlanceEntry> {
        let later = (glance?.changes(after: date) ?? []).map { GlanceEntry(date: $0, content: content, macID: macID) }
        return Timeline(entries: [self] + later, policy: .never)
    }
}

struct QuestionsProvider: TimelineProvider {
    func placeholder(in context: Context) -> GlanceEntry { .sample }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (GlanceEntry) -> Void) {
        if context.isPreview { return completion(.sample) }
        Task { completion(await .current()) }
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<GlanceEntry>) -> Void) {
        Task { completion(await GlanceEntry.current().timeline) }
    }
}

struct MachinesProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> GlanceEntry { .sample }

    func snapshot(for intent: ChooseMacIntent, in context: Context) async -> GlanceEntry {
        context.isPreview ? .sample : await .current(macID: intent.mac?.id)
    }

    func timeline(for intent: ChooseMacIntent, in context: Context) async -> Timeline<GlanceEntry> {
        await GlanceEntry.current(macID: intent.mac?.id).timeline
    }

    #if os(watchOS)
        // The Watch makes its list of complications from these.
        func recommendations() -> [AppIntentRecommendation<ChooseMacIntent>] {
            [AppIntentRecommendation(intent: ChooseMacIntent(), description: "Machines")]
        }
    #endif
}

struct ChooseMacIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Choose a Mac"
    static let description = IntentDescription("The Mac whose machines are shown.")

    @Parameter(title: "Mac", description: "All your Macs when none is chosen.")
    var mac: MacEntity?
}

struct MacEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Mac")
    static let defaultQuery = MacQuery()

    var id: String
    var name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct MacQuery: EntityQuery {
    func entities(for ids: [String]) async throws -> [MacEntity] {
        let known = try await suggestedEntities()
        // One that was removed stays chosen, so that the widget can say so.
        return ids.map { id in known.first { $0.id == id } ?? MacEntity(id: id, name: String(localized: "Removed Mac"))
        }
    }

    func suggestedEntities() async throws -> [MacEntity] {
        await GlanceEntry.current().glance?.macs.map { MacEntity(id: $0.id, name: $0.name) } ?? []
    }
}

extension GlanceEntry {
    static func sample(
        at date: Date = .now, readAgo: TimeInterval? = 60, machines: Int = 4, questions: Int = 1
    ) -> GlanceEntry {
        let all: [Glance.Machine] = [
            .init(id: "1", name: "ubuntu-dev", state: .running, agent: "Claude Code"),
            .init(id: "2", name: "Windows 11", state: .running),
            .init(id: "3", name: "macOS Golden Gate", state: .suspended),
            .init(id: "4", name: "debian-server", state: .off),
        ]
        let asked = [("Claude Code", "ubuntu-dev"), ("Codex", "Windows 11"), ("Codex", "debian-server")]
        return GlanceEntry(
            date: date,
            content: .glance(
                Glance(
                    macs: [
                        .init(
                            id: "mac", name: "Mac Studio", readAt: readAgo.map { date - $0 },
                            machines: Array(all.prefix(machines)))
                    ],
                    questions: asked.prefix(questions).enumerated().map { index, asked in
                        .init(
                            id: QuestionReference(macID: "mac", questionID: "\(index)"), agent: asked.0,
                            machineName: asked.1, expiresAt: date + Double(120 * (index + 1)))
                    })))
    }

    static var sample: GlanceEntry { sample() }
    static var never: GlanceEntry { GlanceEntry(date: .now, content: .never) }
}
