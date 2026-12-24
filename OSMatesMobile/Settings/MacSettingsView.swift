import OSMatesMobileDomain
import OSMatesMobilePresentation
import SwiftUI

struct MacSettingsView: View {
    let id: String
    @Environment(AppModel.self) private var app
    @Environment(Navigation.self) private var navigation
    @State private var isAsking = false
    @State private var isLeftOver = false
    @State private var isNotSaved = false

    var body: some View {
        if let mac = app.library.mac(id) {
            Form {
                Section {
                    LabeledContent("Status") { Text(verbatim: mac.status) }
                    if let address = mac.mac.lastAddress {
                        LabeledContent("Address") {
                            Text(verbatim: address.shortText).textSelection(.enabled)
                        }
                    }
                    if let version = mac.mac.appVersion {
                        LabeledContent("OSMates") { Text(verbatim: version) }
                    }
                    if let version = mac.details?.macOSVersion {
                        LabeledContent("macOS") { Text(verbatim: version) }
                    }
                }
                if let notice = mac.state.failure.map({ MacNotice($0, mac: mac.mac) }) {
                    Section { MacNoticeView(notice: notice, section: MacSection(mac)) }
                }
                Section {
                    Button("Remove This Mac…", role: .destructive) { isAsking = true }
                }
            }
            .navigationTitle(Text(verbatim: mac.mac.name))
            .navigationBarTitleDisplayMode(.inline)
            #if DEBUG
                .task {
                    switch StagedScene.current {
                    case .macRemoval: isAsking = true
                    case .macRemovedHere, .macNotRemoved: remove()
                    default: break
                    }
                }
            #endif
            .alert("Remove “\(mac.mac.name)”?", isPresented: $isAsking) {
                Button("Remove", role: .destructive) { remove() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This \(Device.name) can’t see its machines anymore. To use it again, add it again.")
            }
            .alert("“\(mac.mac.name)” Can’t Be Removed", isPresented: $isNotSaved) {
            } message: {
                Text("Free up some space on this \(Device.name), then try again.")
            }
        } else {
            ContentUnavailableView {
                Label("This Mac Is Removed", systemImage: "checkmark.circle")
            } description: {
                if isLeftOver {
                    Text(
                        "It couldn’t be reached, so it still lists this \(Device.name). To remove it there too, open OSMates > Settings > Remote on the Mac."
                    )
                }
            }
        }
    }

    private func remove() {
        Task {
            do {
                switch try await app.library.remove(id) {
                case .fromBoth: navigation[pagesOf: .settings] = []
                case .fromThisDevice: isLeftOver = true
                }
            } catch {
                isNotSaved = true
            }
            if app.isDemo, app.library.macs.isEmpty { app.leaveDemo() }
        }
    }
}
