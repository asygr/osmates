import OSMatesMobileDomain
import SwiftUI
import WidgetKit

@main
struct OSMatesWatchWidgets: WidgetBundle {
    var body: some Widget {
        QuestionsComplication()
        MachinesComplication()
    }
}

struct QuestionsComplication: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "questions", provider: QuestionsProvider()) { QuestionsAccessory(entry: $0) }
            .configurationDisplayName("Questions")
            .description("Agents that wait for your answer.")
            .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryRectangular, .accessoryInline])
    }
}

struct MachinesComplication: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "machines", intent: ChooseMacIntent.self, provider: MachinesProvider()) {
            MachinesAccessory(entry: $0)
        }
        .configurationDisplayName("Machines")
        .description("The machines on your Macs, as OSMates last saw them.")
        .supportedFamilies([.accessoryRectangular])
    }
}

#Preview("Questions", as: .accessoryCircular) {
    QuestionsComplication()
} timeline: {
    GlanceEntry.sample(questions: 2)
    GlanceEntry.sample(questions: 0)
    GlanceEntry.never
}

#Preview("Machines", as: .accessoryRectangular) {
    MachinesComplication()
} timeline: {
    GlanceEntry.sample
    GlanceEntry.sample(readAgo: 3 * 3600)
    GlanceEntry.never
}
