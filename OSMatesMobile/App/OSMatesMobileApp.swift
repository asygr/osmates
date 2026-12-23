import OSMatesMobileDomain
import OSMatesMobilePresentation
import SwiftUI

@main
struct OSMatesMobileApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate
    @Environment(\.scenePhase) private var scenePhase

    private var composition: Composition { delegate.composition }

    var body: some Scene {
        WindowGroup {
            switch composition {
            case .ready(let model): RootView(app: model).environment(model)
            case .failed: NoStorageView()
            }
        }
        .commands { AppCommands() }
        .onChange(of: scenePhase, initial: true) { _, phase in phaseChanged(phase) }
        WindowGroup("Machine", for: MachineReference.self) { $machine in
            if let machine, case .ready(let model) = composition {
                NavigationStack { ScreenPage(reference: machine, place: .window) }.environment(model)
            }
        }
    }

    private func phaseChanged(_ phase: ScenePhase) {
        guard case .ready(let model) = composition else { return }
        switch phase {
        case .active:
            model.start()
            Task { await model.enterForeground() }
        case .background: Task { await model.enterBackground() }
        default: break
        }
    }
}

private struct NoStorageView: View {
    var body: some View {
        ContentUnavailableView(
            "OSMates Can’t Open Its Folder", systemImage: "externaldrive.badge.exclamationmark",
            description: Text("Free up some space on this device, then open OSMates again."))
    }
}
