import OSMatesMobileDomain
import SwiftUI

// What an Allow gives, one part to a row. The parts' words are the Mac's.
struct QuestionSubjectSections: View {
    let question: AgentQuestion
    @Binding var added: Set<String>
    let isWaiting: Bool

    var body: some View {
        switch question.subject {
        case .useMachine(let access), .createMachines(let access):
            Section("What It Can Do") {
                ForEach(question.allowedScopes.isEmpty ? access.needed : question.allowedScopes) {
                    Text(verbatim: $0.title)
                }
                if let name = access.administrator {
                    LabeledContent("Administrator") { Text(verbatim: name) }
                }
            }
            if isWaiting, question.canBeAllowedHere, !access.offered.isEmpty {
                Section {
                    ForEach(access.offered) { offer in
                        Toggle(isOn: $added[contains: offer.id]) { Text(verbatim: offer.title) }
                    }
                } header: {
                    Text("You Can Also Allow")
                } footer: {
                    Text("The agent works without these.")
                }
            }
            FolderSection(folders: access.folders)
        case .useAgain(let restored):
            ForEach(restored.indices, id: \.self) { index in
                RestoredSection(restored: restored[index])
            }
        case .copyFile(let copy):
            Section("File") {
                switch copy.isToMac {
                case true?:
                    PathRow(label: "From the Machine", path: copy.guestPath)
                    PathRow(label: "To the Mac", path: copy.macPath)
                case false?:
                    PathRow(label: "From the Mac", path: copy.macPath)
                    PathRow(label: "To the Machine", path: copy.guestPath)
                case nil:
                    PathRow(label: "On the Mac", path: copy.macPath)
                    PathRow(label: "In the Machine", path: copy.guestPath)
                }
            }
        case .readFile(let path, let purpose):
            Section("File") {
                PathRow(label: "On the Mac", path: path)
                if !purpose.isEmpty { Text(verbatim: purpose) }
            }
        case .deleteMachine(let count):
            Section {
                LabeledContent("Snapshots") { Text(count, format: .number) }
                Label("This can’t be undone.", systemImage: "exclamationmark.triangle")
            }
        case .forwardPorts(let forwards):
            ForEach(forwards.indices, id: \.self) { index in
                PortSection(forward: forwards[index])
            }
        case .reachAddress(let destination):
            Section("Address") {
                PathRow(label: "Address", path: destination.address)
                if let ports = destination.ports {
                    LabeledContent("Port") {
                        Text(verbatim: [destination.transport, ports].compactMap(\.self).joined(separator: " "))
                    }
                }
                if let reason = destination.reason { PathRow(label: "The Agent’s Reason", path: reason) }
            }
        case .other: EmptyView()
        }
    }
}

extension Set<String> {
    // For a toggle.
    fileprivate subscript(contains id: String) -> Bool {
        get { contains(id) }
        set { if newValue { insert(id) } else { remove(id) } }
    }
}

// The whole path: its end is what tells two files apart.
private struct PathRow: View {
    let label: LocalizedStringKey
    let path: String

    var body: some View {
        VStack(alignment: .leading) {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text(verbatim: path).textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct FolderSection: View {
    let folders: [SharedFolder]

    var body: some View {
        if !folders.isEmpty {
            Section("Folders of the Mac") {
                ForEach(folders, id: \.self) { folder in
                    PathRow(label: folder.isReadOnly ? "Read Only" : "Read and Write", path: folder.path)
                }
            }
        }
    }
}

private struct RestoredSection: View {
    let restored: AgentQuestion.Restored

    var body: some View {
        Section {
            ForEach(restored.scopes) { Text(verbatim: $0.title) }
            ForEach(restored.folders, id: \.self) { folder in
                PathRow(label: folder.isReadOnly ? "Read Only" : "Read and Write", path: folder.path)
            }
            if let duration = restored.duration {
                LabeledContent("Allowed For") { Text(verbatim: duration) }
            }
        } header: {
            if let name = restored.machineName { Text(verbatim: name) } else { Text("What It Can Do") }
        }
    }
}

private struct PortSection: View {
    let forward: AgentQuestion.Forward

    var body: some View {
        Section("Port") {
            // A port isn't a quantity, so no separator.
            LabeledContent("On the Mac") { Text(verbatim: "\(forward.transport) \(forward.macPort)") }
            LabeledContent("In the Machine") {
                Text(
                    verbatim: [forward.guestAddress, String(forward.guestPort)].compactMap(\.self).joined(
                        separator: " "))
            }
        }
    }
}
