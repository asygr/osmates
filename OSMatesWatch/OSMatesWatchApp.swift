import OSMatesMobileDomain
import OSMatesMobilePresentation
import SwiftUI
import WatchKit

@main
struct OSMatesWatchApp: App {
    @WKApplicationDelegateAdaptor private var delegate: WatchDelegate
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            switch delegate.composition {
            case .ready(let model): WatchRootView(app: model).environment(model)
            case .failed:
                ContentUnavailableView(
                    "OSMates Can’t Open Its Folder", systemImage: "externaldrive.badge.exclamationmark",
                    description: Text("Free up some space on your Apple Watch, then open OSMates again."))
            }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in phaseChanged(phase) }
    }

    private func phaseChanged(_ phase: ScenePhase) {
        guard case .ready(let model) = delegate.composition else { return }
        switch phase {
        case .active:
            model.start()
            Task { await model.enterForeground() }
        case .background:
            WatchDelegate.planRefresh()
            Task { await model.enterBackground() }
        default: break
        }
    }
}

final class WatchDelegate: NSObject, WKApplicationDelegate {
    // The system gives an app with a complication about four an hour.
    private static let refreshInterval: TimeInterval = 20 * 60

    let composition = WatchComposition.make()

    static func planRefresh() {
        WKApplication.shared().scheduleBackgroundRefresh(
            withPreferredDate: .now + refreshInterval, userInfo: nil
        ) { _ in }
    }

    func applicationDidFinishLaunching() { Self.planRefresh() }

    func handle(_ tasks: Set<WKRefreshBackgroundTask>) {
        for task in tasks {
            switch (task, composition) {
            case (is WKApplicationRefreshBackgroundTask, .ready(let model)),
                (is WKWatchConnectivityRefreshBackgroundTask, .ready(let model)):
                Self.planRefresh()
                let work = Task {
                    if WKApplication.shared().applicationState != .active { await model.refresh() }
                    task.setTaskCompletedWithSnapshot(false)
                }
                task.expirationHandler = { work.cancel() }
            default: task.setTaskCompletedWithSnapshot(false)
            }
        }
    }
}
