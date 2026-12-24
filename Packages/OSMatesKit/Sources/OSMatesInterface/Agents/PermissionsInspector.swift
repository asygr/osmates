import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// Who the selected row's agent is, by its signature, and what it says it is.
struct PermissionsInspector: View {
    let client: AgentClient?
    let known: KnownClient?

    var body: some View {
        if let client {
            Form {
                Section {
                    HStack(spacing: 12) {
                        ClientIcon(executable: client.executable)
                        Text(verbatim: AgentWords.name(client))
                            .font(.headline)
                            .accessibilityAddTraits(.isHeader)
                    }
                }
                Section {
                    if let signer = client.signer {
                        row(Text("Signed By", bundle: .module), signer)
                    }
                    if let organization = client.organization {
                        row(Text("Organization", bundle: .module), organization)
                    }
                    row(Text("Signature", bundle: .module), AgentWords.kind(client.kind))
                    if let program = client.executable {
                        row(Text("Program", bundle: .module), AgentWords.macPath(program))
                    }
                    if let reported = client.reportedName {
                        row(Text("Calls Itself", bundle: .module), GuestText.quoted(reported))
                    }
                }
                if let known {
                    Section {
                        row(Text("First Seen", bundle: .module), Formats.precise(known.firstSeen))
                        row(Text("Last Seen", bundle: .module), Formats.precise(known.lastSeen))
                    }
                }
            }
            .formStyle(.grouped)
            .accessibilityIdentifier("agents.permissions.inspector")
        } else {
            ContentUnavailableView(
                String(localized: "No Agent Selected", bundle: .module), systemImage: "person.badge.key")
        }
    }

    private func row(_ label: Text, _ value: String) -> some View {
        ReadableRow(label) {
            Text(verbatim: value)
                .textSelection(.enabled)
        }
    }
}
