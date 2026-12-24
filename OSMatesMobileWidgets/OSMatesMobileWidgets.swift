import OSMatesMobileDomain
import SwiftUI
import WidgetKit

@main
struct OSMatesMobileWidgets: WidgetBundle {
    var body: some Widget {
        MachinesWidget()
        QuestionsWidget()
    }
}

struct MachinesWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "machines", intent: ChooseMacIntent.self, provider: MachinesProvider()) {
            MachinesWidgetView(entry: $0)
        }
        .configurationDisplayName("Machines")
        .description("The machines on your Macs, as OSMates last saw them.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge, .accessoryRectangular])
    }
}

struct QuestionsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "questions", provider: QuestionsProvider()) { QuestionsWidgetView(entry: $0) }
            .configurationDisplayName("Questions")
            .description("Agents that wait for your answer.")
            .supportedFamilies([
                .systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular, .accessoryInline,
            ])
    }
}

private struct MachinesWidgetView: View {
    let entry: GlanceEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        if family == .accessoryRectangular {
            MachinesAccessory(entry: entry)
        } else {
            SystemWidget(title: title, readAt: entry.machinesReadAt, notice: entry.machinesNotice) {
                // As many rows as fit, at any text size.
                ViewThatFits(in: .vertical) {
                    ForEach(counts, id: \.self) { count in rows(count) }
                }
            }
            .widgetURL(GlanceLink.machines.url)
        }
    }

    private var title: Text {
        entry.macs.count == 1 ? Text(verbatim: entry.macs[0].name) : Text("Machines")
    }

    private var machines: [(machine: Glance.Machine, reference: MachineReference)] {
        let all = entry.macs.flatMap { mac in
            mac.machines(at: entry.date).map { ($0, MachineReference(macID: mac.id, machineID: $0.id)) }
        }
        return all.filter(\.0.state.isOn) + all.filter { !$0.0.state.isOn }
    }

    private var counts: [Int] {
        let most =
            switch family {
            case .systemSmall, .systemMedium: 4
            default: 10
            }
        return Array((1...max(1, min(most, machines.count))).reversed())
    }

    private func rows(_ count: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(machines.prefix(count), id: \.reference) { item in
                // A small widget is one target.
                if family != .systemSmall, let url = GlanceLink.machine(item.reference).url {
                    Link(destination: url) { MachineLine(machine: item.machine, isWide: true) }
                } else {
                    MachineLine(machine: item.machine, isWide: false)
                }
            }
        }
    }
}

private struct MachineLine: View {
    let machine: Glance.Machine
    let isWide: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: machine.state.symbol)
                .foregroundStyle(machine.state.isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.secondary))
                .widgetAccentable()
                .accessibilityHidden(isWide)
                .accessibilityLabel(Text(verbatim: machine.state.title))
            Text(verbatim: machine.name).lineLimit(1).foregroundStyle(Color.primary).privacySensitive()
            if isWide {
                Spacer(minLength: 8)
                Text(verbatim: machine.agent ?? machine.state.title)
                    .lineLimit(1)
                    .foregroundStyle(Color.secondary)
                    .privacySensitive(machine.agent != nil)
            }
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }
}

private struct QuestionsWidgetView: View {
    let entry: GlanceEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .systemSmall, .systemMedium:
            SystemWidget(title: Text("Questions"), readAt: entry.questionsReadAt, notice: entry.questionsNotice) {
                if family == .systemSmall { summary } else { list }
            }
            .widgetURL(entry.questionsURL)
        default: QuestionsAccessory(entry: entry)
        }
    }

    private var summary: some View {
        ViewThatFits(in: .vertical) {
            summary(lines: 2)
            summary(lines: 1)
        }
    }

    private func summary(lines: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(entry.questions.count, format: .number)
                .font(.title.weight(.semibold))
                .widgetAccentable()
                .accessibilityLabel(Text("\(entry.questions.count) questions"))
            Text(verbatim: entry.agents).font(.subheadline).lineLimit(lines)
                .fixedSize(horizontal: false, vertical: true).privacySensitive()
        }
    }

    private var list: some View {
        ViewThatFits(in: .vertical) {
            ForEach(Array((1...max(1, min(3, entry.questions.count))).reversed()), id: \.self) { count in
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(entry.questions.prefix(count)) { question in
                        if let url = GlanceLink.question(question.id).url {
                            Link(destination: url) { QuestionLine(question: question) }
                        }
                    }
                }
            }
        }
    }
}

private struct QuestionLine: View {
    let question: Glance.Question

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "questionmark.bubble.fill")
                .foregroundStyle(.tint)
                .widgetAccentable()
                .accessibilityHidden(true)
            Text(verbatim: question.agent).lineLimit(1).foregroundStyle(Color.primary)
            Spacer(minLength: 8)
            if let machine = question.machineName {
                Text(verbatim: machine).lineLimit(1).foregroundStyle(Color.secondary)
            }
        }
        .font(.subheadline)
        .privacySensitive()
        .accessibilityElement(children: .combine)
    }
}

// The title and the time of the news over whatever the widget shows.
private struct SystemWidget<Content: View>: View {
    let title: Text
    let readAt: Date?
    let notice: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            title.font(.headline).lineLimit(1).privacySensitive().accessibilityAddTraits(.isHeader)
            Group {
                if let notice {
                    Text(verbatim: notice).font(.subheadline).foregroundStyle(.secondary)
                } else {
                    content
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            if let readAt {
                Text(verbatim: readAt.lastUpdated)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .containerBackground(.background, for: .widget)
    }
}

#Preview("Machines", as: .systemMedium) {
    MachinesWidget()
} timeline: {
    GlanceEntry.sample
    GlanceEntry.sample(readAgo: 3 * 3600)
    GlanceEntry.sample(machines: 0)
    GlanceEntry.sample(readAgo: nil)
    GlanceEntry.never
}

#Preview("Machines, small", as: .systemSmall) {
    MachinesWidget()
} timeline: {
    GlanceEntry.sample
}

#Preview("Machines, large", as: .systemLarge) {
    MachinesWidget()
} timeline: {
    GlanceEntry.sample
}

#Preview("Questions", as: .systemSmall) {
    QuestionsWidget()
} timeline: {
    GlanceEntry.sample(questions: 1)
    GlanceEntry.sample(questions: 3)
    GlanceEntry.sample(questions: 0)
    GlanceEntry.never
}

#Preview("Questions, medium", as: .systemMedium) {
    QuestionsWidget()
} timeline: {
    GlanceEntry.sample(questions: 3)
}

#Preview("Questions, Lock Screen", as: .accessoryRectangular) {
    QuestionsWidget()
} timeline: {
    GlanceEntry.sample(questions: 1)
    GlanceEntry.sample(questions: 3)
    GlanceEntry.sample(questions: 0)
}
