import Foundation
import OSMatesMobileApplication
import OSMatesMobileClient
import OSMatesMobileDemo
import OSMatesMobileDevice
import OSMatesMobileDomain
import OSMatesMobileKeys
import OSMatesMobilePresentation
import OSMatesMobileQuestions
import OSMatesMobileTerminal
import UIKit
import WidgetKit

// The one place that knows every adapter.
enum Composition {
    case ready(AppModel)
    case failed

    static func make() -> Composition {
        #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-still") { UIView.setAnimationsEnabled(false) }
            if let scene = StagedScene.current { return .ready(scene.model(device: device, agent: agent)) }
        #endif
        let features = BuildFeatures.current
        guard let folder = try? features.folder() else { return .failed }
        let keys = EnclaveKeys(
            reason: String(localized: "Confirm this with your Mac", comment: "Beside Touch ID"),
            group: features.appGroup)
        let library = MacLibrary(
            store: MacFile(folder: folder), connector: MacConnector(keys: keys, agent: agent), paths: PathMonitor())
        let cloud = CloudMailbox(
            records: features.cloudContainer.map { CloudKitRecords(container: $0, alerts: alerts) }, keys: keys)
        let desk = QuestionDesk(
            library: library, signer: AnswerSigner(keys: keys), cloud: cloud, store: QuestionFile(folder: folder),
            notices: notices)
        return .ready(
            AppModel(
                desk: desk, shells: SSHShells(keys: keys), service: PairingClient(keys: keys, agent: agent),
                device: device, hasPasscode: { DeviceOwner.hasPasscode },
                glances: features.appGroup.map { _ in glances(in: folder) },
                watch: WatchPairing(link: WatchSession(), library: library), makeDemo: { try demo(agent: agent) }))
    }

    // Only in the folder the widgets can read.
    private static func glances(in folder: URL) -> GlanceKeeper {
        GlanceKeeper(store: GlanceFile(folder: folder)) { WidgetCenter.shared.reloadAllTimelines() }
    }

    // iCloud's notifications name them by their keys in the String Catalog.
    private static let alerts = CloudAlerts(
        question: LocalizedStringResource("An agent is waiting for your answer").key,
        closing: LocalizedStringResource("A question was answered or is over").key)

    static let notices = SystemNotices(
        words: NoticeWords(
            allow: String(localized: "Allow"), deny: String(localized: "Don’t Allow"),
            keep: AgentQuestion.keepText, hidden: String(localized: "An agent asks for your permission"),
            question: { $0.noticeText },
            lost: { failure, mac in
                switch failure {
                case .notSent: String(localized: "“\(mac)” didn’t get your answer. Answer again.")
                case .gone: String(localized: "This question isn’t on “\(mac)” anymore.")
                case .refused: String(localized: "“\(mac)” didn’t take your answer. Answer in OSMates.")
                case .failed: String(localized: "Your answer wasn’t sent. Answer in OSMates.")
                }
            }))

    // Without a passcode the demo is refused as on a real Mac.
    static func confirmForDemo(_ reason: String) async throws {
        guard DeviceOwner.hasPasscode else { throw MacFailure.cannotConfirm }
        try await DeviceOwner.confirm(reason)
    }

    static func demo(agent: UserAgent) throws -> (QuestionDesk, any ShellOpening) {
        let mac = try DemoMac(name: String(localized: "Demo Mac"), agent: agent, confirm: confirmForDemo)
        let desk = QuestionDesk(
            library: MacLibrary(store: DemoStore([mac.paired]), connector: mac, paths: NoPaths()), signer: mac.signer,
            cloud: NoCloud(), store: DemoQuestionStore(), notices: NoNotices())
        return (desk, mac.shells)
    }

    private static var agent: UserAgent {
        UserAgent(
            appVersion: AppVersion.current, model: model,
            system: "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)")
    }

    private static var device: DeviceDescription {
        DeviceDescription(
            name: UIDevice.current.name, kind: UIDevice.current.userInterfaceIdiom == .pad ? .iPad : .iPhone,
            model: model)
    }

    // As in iPhone18,1.
    private static var model: String {
        var system = utsname()
        uname(&system)
        return withUnsafeBytes(of: &system.machine) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}

enum AppVersion {
    static var current: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }
}
