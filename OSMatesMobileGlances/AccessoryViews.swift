import OSMatesMobileDomain
import SwiftUI
import WidgetKit

struct QuestionsAccessory: View {
    let entry: GlanceEntry
    @Environment(\.widgetFamily) private var family

    private var count: Int { entry.questions.count }
    private var hasNews: Bool { entry.glance != nil }

    var body: some View {
        Group {
            switch family {
            case .accessoryInline: inline
            case .accessoryRectangular: rectangular
            #if os(watchOS)
                case .accessoryCorner:
                    symbol.font(.title2).widgetLabel { inline }
            #endif
            default: circular
            }
        }
        .widgetURL(entry.questionsURL)
        .containerBackground(.clear, for: .widget)
    }

    private var symbol: some View {
        Image(systemName: count > 0 ? "questionmark.bubble.fill" : "questionmark.bubble").widgetAccentable()
    }

    @ViewBuilder private var inline: some View {
        if count > 0 {
            Label("\(count) questions", systemImage: "questionmark.bubble")
        } else {
            Label("No Questions", systemImage: "questionmark.bubble")
        }
    }

    private var circular: some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: 0) {
                symbol.font(.caption)
                if hasNews { Text(count, format: .number).font(.title2.weight(.semibold)) }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(hasNews ? Text("\(count) questions") : Text("Open OSMates to see questions."))
    }

    private var rectangular: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let notice = entry.questionsNotice {
                Label("Questions", systemImage: "questionmark.bubble").font(.headline).widgetAccentable()
                Text(verbatim: notice)
                HStack(spacing: 4) { ReadAtText(time: entry.questionsReadAt) }.foregroundStyle(.secondary)
            } else {
                Label("\(count) questions", systemImage: "questionmark.bubble.fill").font(.headline).widgetAccentable()
                Text(verbatim: entry.agents).lineLimit(1).privacySensitive()
                if count == 1, let machine = entry.questions[0].machineName {
                    Text(verbatim: machine).lineLimit(1).foregroundStyle(.secondary).privacySensitive()
                } else {
                    ReadAtText(time: entry.questionsReadAt).foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct MachinesAccessory: View {
    let entry: GlanceEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let notice = entry.machinesNotice {
                Label("Machines", systemImage: "desktopcomputer").font(.headline).widgetAccentable()
                Text(verbatim: notice)
            } else {
                HStack {
                    Label {
                        Text(verbatim: entry.machinesOn)
                    } icon: {
                        Image(systemName: "desktopcomputer")
                    }
                    .font(.headline)
                    .widgetAccentable()
                    Spacer(minLength: 4)
                    ReadAtText(time: entry.machinesReadAt).font(.caption2).foregroundStyle(.secondary)
                }
                ForEach(entry.macs.flatMap { mac in mac.machines(at: entry.date) }.prefix(2)) { machine in
                    Label {
                        Text(verbatim: machine.name).privacySensitive()
                    } icon: {
                        Image(systemName: machine.state.symbol)
                    }
                    .lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .widgetURL(GlanceLink.machines.url)
        .containerBackground(.clear, for: .widget)
    }
}
