import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// How to reach a machine: the command ssh takes and the address it dials, a terminal or VS Code on it (ADR-0056), ssh
// by name's Turn On… to Settings, and what the guest agent still needs from the person (ADR-0081, ADR-0090, ADR-0117).
struct OverviewConnect: View {
    @Environment(\.libraryHandlers) private var handlers
    @Environment(\.overviewHandlers) private var overview
    let facts: MachineOverviewFacts

    var body: some View {
        let entry = facts.entry
        let agent = entry.state == .running ? facts.info?.agent : nil
        let neverAnswered = facts.info?.agentNeverAnswered == true ? entry.configuration : nil
        let refused = agent?.session?.isAccessibilityAllowed == false
        if entry.isInLibrary || agent?.guest != nil || neverAnswered != nil {
            PageSection(String(localized: "Connect", bundle: .module)) {
                addresses(agent)
                if entry.isInLibrary, takesSSH {
                    buttons
                    if let note = OverviewWords.sshNote(entry) {
                        Text(verbatim: note)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("overview.ssh.note")
                    }
                    if !facts.ssh.byName {
                        byName
                    }
                }
                if refused {
                    accessibility(agent?.guest)
                }
                if let configuration = neverAnswered {
                    install(configuration)
                }
            }
        }
    }

    private var takesSSH: Bool { facts.entry.system?.hasAccount != false }

    private func addresses(_ agent: GuestAgentStatus?) -> some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 8) {
            if facts.entry.isInLibrary {
                if takesSSH {
                    row(Text("SSH", bundle: .module)) {
                        command(facts.ssh.command, identifier: "overview.ssh.command")
                    }
                }
                row(Text("Address", bundle: .module)) {
                    if let address = facts.ssh.address {
                        Text(verbatim: address.description)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("overview.address")
                        CopyButton(
                            text: address.description, help: String(localized: "Copy the address", bundle: .module))
                    } else {
                        Text(verbatim: noAddress)
                            .accessibilityIdentifier("overview.address")
                    }
                }
            }
            if let others = otherAddresses(agent) {
                row(
                    facts.entry.isInLibrary
                        ? Text("Other Addresses", bundle: .module) : Text("Addresses", bundle: .module)
                ) {
                    Text(verbatim: others)
                        .textSelection(.enabled)
                }
            }
        }
    }

    private func row(_ label: Text, @ViewBuilder value: () -> some View) -> some View {
        GridRow {
            label
                .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                value()
            }
        }
    }

    private func command(_ text: String, identifier: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: text)
                .monospaced()
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(identifier)
            CopyButton(text: text, help: String(localized: "Copy it, to paste it in a terminal", bundle: .module))
                .accessibilityIdentifier("\(identifier).copy")
        }
    }

    private var buttons: some View {
        ButtonRow {
            // A headless machine has it in the heading.
            if facts.entry.hasDisplay {
                ForEach(facts.items([.openTerminal], offers: handlers.offers)) { item in
                    MachineActionButton(item: item, entry: facts.entry)
                        .disabled(facts.ssh.isOpening)
                }
            }
            if facts.ssh.hasVSCode {
                vsCode
            }
            if facts.ssh.isOpening {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel(Text("Opening", bundle: .module))
            }
        }
        .controlSize(.large)
    }

    private var byName: some View {
        Notice(
            symbol: "character.cursor.ibeam", title: String(localized: "Reach it by name with ssh", bundle: .module),
            text: String(
                localized: "ssh, scp and editors then reach it as \(facts.ssh.hostName).", bundle: .module)
        ) {
            Button(String(localized: "Turn On…", bundle: .module)) { overview.turnOnSSHByName() }
                .help(String(localized: "Open Settings at ssh by Name", bundle: .module))
                .accessibilityIdentifier("overview.ssh.turnOn")
        }
    }

    // VS Code's Remote-SSH reads ~/.ssh/config, so it reaches the machine only by name.
    private var vsCode: some View {
        let item = facts.actions.item(.openVSCode)
        let help =
            if !facts.ssh.byName {
                String(localized: "VS Code reaches the machine by name: turn on ssh by name first.", bundle: .module)
            } else {
                item.refusal.flatMap { OverviewWords.reason($0, of: facts.entry) } ?? item.action.help
            }
        return Button(MachineAction.openVSCode.title) { handlers.perform(.openVSCode, facts.entry) }
            .disabled(!item.isEnabled || !facts.ssh.byName || facts.ssh.isOpening || !handlers.isAvailable)
            .help(help)
            .accessibilityIdentifier("overview.openVSCode")
    }

    private var noAddress: String {
        facts.entry.canOpenSSH
            ? String(localized: "None yet", bundle: .module)
            : String(localized: "Shown while it runs", bundle: .module)
    }

    private func otherAddresses(_ agent: GuestAgentStatus?) -> String? {
        let others = (agent?.guest?.addresses ?? []).map(\.address).filter {
            !facts.entry.isInLibrary || $0 != facts.ssh.address?.description
        }
        return others.isEmpty ? nil : others.joined(separator: ", ")
    }

    // A person allows OSMates Agent in the guest's own settings; its clones keep it (ADR-0081).
    private func accessibility(_ guest: GuestInfo?) -> some View {
        let pane = guest.flatMap(MacAccessibilityPane.init(guest:))
        return Notice(
            symbol: "accessibility",
            title: String(localized: "Agents can’t read its screen’s elements", bundle: .module),
            text: String(
                localized:
                    "Allow OSMates Agent in the machine’s \(MacAccessibilityPane.path(of: pane)). Its clones keep it.",
                bundle: .module),
            identifier: "overview.accessibility")
    }

    @ViewBuilder private func install(_ configuration: MachineDetails) -> some View {
        let hint = OverviewWords.agentInstall(
            configuration.operatingSystem, imported: configuration.takesAgentFromDisc)
        Notice(
            symbol: "shippingbox", title: String(localized: "Guest Agent Not Installed", bundle: .module),
            text: hint.explanation, identifier: "overview.agentInstall")
        if let text = hint.command {
            command(text, identifier: "overview.agentInstall.command")
        }
    }
}
