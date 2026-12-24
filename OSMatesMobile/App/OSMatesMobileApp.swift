import OSMatesMobileDomain
import OSMatesMobilePresentation
import SwiftUI

@main
struct OSMatesMobileApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate
    @Environment(\.scenePhase) private var scenePhase
    // On its way to the background.
    @State private var leaving: Task<Void, Never>?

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
            leaving?.cancel()
            model.start()
            Task { await model.enterForeground() }
        case .background: leave(model)
        default: break
        }
    }

    // A file under way and an open terminal end with the connection, so they get the half minute the system gives.
    private func leave(_ model: AppModel) {
        let work = Task { await model.finishWork() }
        let time = UIApplication.shared.beginBackgroundTask { work.cancel() }
        leaving?.cancel()
        leaving = Task {
            await withTaskCancellationHandler {
                await work.value
            } onCancel: {
                work.cancel()
            }
            if !Task.isCancelled { await model.enterBackground() }
            UIApplication.shared.endBackgroundTask(time)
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
