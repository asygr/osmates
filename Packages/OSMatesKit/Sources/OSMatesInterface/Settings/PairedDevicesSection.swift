import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// Settings > Remote: the iPhones and iPads that may use this Mac, each Watch under its iPhone.
struct PairedDevicesSection: View {
    let devices: PairedDevicesModel
    let add: () -> Void
    @State private var removing: PairedDevice?

    var body: some View {
        Section {
            if sorted.isEmpty {
                Text("No iPhone or iPad is paired yet.", bundle: .module)
            }
            ForEach(sorted) { device in
                LabeledContent {
                    Button {
                        removing = device
                    } label: {
                        Text("Remove…", bundle: .module)
                    }
                    .accessibilityLabel(Text(verbatim: RemoteWords.remove(device.name)))
                } label: {
                    Label {
                        Text(verbatim: device.name)
                    } icon: {
                        Image(systemName: DeviceWords.symbol(device.kind))
                            .accessibilityHidden(true)
                    }
                    Text(verbatim: DeviceWords.listed(device))
                        .foregroundStyle(.primary)
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("settings.remote.device.\(device.id)")
            }
            ButtonRow(alignment: .trailing) {
                Button(action: add) {
                    Text("Add iPhone or iPad…", bundle: .module)
                }
                .disabled(!devices.isServed)
                .help(Text("Show a code that pairs an iPhone or iPad with this Mac", bundle: .module))
                .accessibilityIdentifier("settings.remote.addDevice")
            }
        } header: {
            Text(SettingsItem.pairedDevices.title)
        } footer: {
            if !devices.isServed {
                Text("To add one, turn on This Network.", bundle: .module)
                    .foregroundStyle(.primary)
            }
        }
        .settingsItem(.pairedDevices)
        .confirmationDialog(
            Text("Remove “\(removing?.name ?? "")”?", bundle: .module),
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            titleVisibility: .visible
        ) {
            Button(role: .destructive) {
                if let device = removing {
                    Task { await devices.remove(device) }
                }
            } label: {
                Text("Remove", bundle: .module)
            }
        } message: {
            if let device = removing { Text(verbatim: DeviceWords.removal(of: device, among: devices.devices)) }
        }
    }

    private var sorted: [PairedDevice] {
        // Macs have a section of their own.
        devices.devices.filter { $0.owner == nil && $0.kind != .mac }.sorted { $0.pairedAt < $1.pairedAt }.flatMap {
            owner in
            [owner] + devices.devices.filter { $0.owner == owner.id }
        }
    }
}
