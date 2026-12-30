import AppKit
import OSMatesApplication
import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// Each part as its own pane sets it, then Isolate… (ADR-0243).
struct ReachSection: View {
    let model: MachineSettingsModel
    let reach: MachineReach

    var body: some View {
        Section {
            if !model.isMobile {
                row(MachineSettingsWords.reachShares, MachineSettingsWords.shares(reach.shares))
            }
            if let clipboard = reach.clipboard {
                row(MachineSettingsWords.reachClipboard, clipboard.title)
            }
            if let dragAndDrop = reach.dragAndDrop {
                row(MachineSettingsWords.reachDragAndDrop, MachineSettingsWords.onOff(dragAndDrop))
            }
            if let macPrinter = reach.macPrinter {
                row(MachineSettingsWords.reachMacPrinter, MachineSettingsWords.onOff(macPrinter))
            }
            row(MachineSettingsWords.reachNetwork, MachineSettingsWords.network(reach.network))
            if !model.isMobile {
                row(MachineSettingsWords.reachCredentials, MachineSettingsWords.listed(reach.credentials))
                row(MachineSettingsWords.reachUSB, MachineSettingsWords.listed(reach.usbDevices.map(\.displayName)))
            }
            row(MachineSettingsWords.reachForwards, MachineSettingsWords.forwards(reach.forwards))
            if let agents = reach.agents {
                row(MachineSettingsWords.reachAgents, MachineSettingsWords.listed(agents.map(\.client)))
            }
            HStack {
                Spacer()
                if model.isIsolating {
                    ProgressView()
                        .controlSize(.small)
                }
                Button {
                    ask()
                } label: {
                    Text(MachineAction.isolate.title)
                }
                .disabled(reach.reachesNothing || model.isIsolating || model.configuration?.isTemplate == true)
                .help(MachineAction.isolate.help)
                .accessibilityIdentifier("settings.isolate")
            }
            SettingProblem(model.error(of: .isolate))
        } header: {
            Text(MachineSettingsItem.reach.title)
        } footer: {
            Text(verbatim: MachineSettingsWords.reachFooter(reach, machine: model.name, isMobile: model.isMobile))
                .foregroundStyle(.secondary)
        }
        .settingsItem(.reach)
    }

    private func row(_ label: String, _ value: String) -> some View {
        LabeledContent {
            Text(verbatim: value)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        } label: {
            Text(verbatim: label)
        }
    }

    private func ask() {
        let model = model
        IsolateQuestion.ask(
            machine: model.name, isMobile: model.isMobile, mode: reach.network.mode, on: NSApp.keyWindow
        ) { network in
            guard let network else { return }
            Task { await model.isolate(network) }
        }
    }
}
