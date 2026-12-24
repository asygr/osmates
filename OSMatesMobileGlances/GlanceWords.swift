import OSMatesMobileDomain
import SwiftUI

extension GlanceEntry {
    // Why no machine is shown.
    var machinesNotice: String? {
        guard case .glance(let glance) = content else { return String(localized: "Open OSMates to see your machines.") }
        if macs.isEmpty {
            return glance.macs.isEmpty
                ? String(localized: "Add a Mac in OSMates.") : String(localized: "This Mac isn’t in OSMates anymore.")
        }
        if machinesReadAt == nil { return String(localized: "Your Mac wasn’t reached yet.") }
        return macs.allSatisfy(\.machines.isEmpty) ? String(localized: "No machines.") : nil
    }

    var questionsNotice: String? {
        guard case .glance(let glance) = content else { return String(localized: "Open OSMates to see questions.") }
        if glance.macs.isEmpty { return String(localized: "Add a Mac in OSMates.") }
        return questions.isEmpty ? String(localized: "No Questions") : nil
    }

    // The agents, each once.
    var agents: String {
        var seen: Set<String> = []
        return questions.map(\.agent).filter { seen.insert($0).inserted }.formatted(.list(type: .and))
    }

    var machinesOn: String {
        let all = macs.flatMap(\.machines)
        return String(localized: "\(all.count { $0.state.isOn }) of \(all.count) on", comment: "Machines")
    }

    // One question is opened by itself, more in their list.
    var questionsURL: URL? {
        (questions.count == 1 ? GlanceLink.question(questions[0].id) : .questions).url
    }
}

// Always a time and never an age: what a widget shows is what a Mac said then.
struct ReadAtText: View {
    let time: Date?

    var body: some View {
        if let time {
            Text(verbatim: time.shortMoment)
                .accessibilityLabel(Text(verbatim: time.lastUpdated))
        }
    }
}
