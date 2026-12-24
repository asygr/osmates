import Foundation
import OSMatesMobileApplication
import OSMatesMobileClient
import OSMatesMobileDemo
import OSMatesMobileDevice
import OSMatesMobileDomain
import OSMatesMobileKeys
import OSMatesMobilePresentation
import OSMatesMobileQuestions
import WatchKit
import WidgetKit

// The one place that knows every adapter.
enum WatchComposition {
    case ready(WatchAppModel)
    case failed

    static func make() -> WatchComposition {
        #if DEBUG
            if let scene = StagedWatchScene.current { return .ready(scene.model(agent: agent)) }
        #endif
        let features = BuildFeatures.current
        guard let folder = try? features.folder() else { return .failed }
        // Without a key that asks for the person: a Watch only gives the answers that need none.
        let keys = EnclaveKeys(reason: "", group: features.appGroup, confirms: false)
        let library = MacLibrary(
            store: MacFile(folder: folder), connector: MacConnector(keys: keys, agent: agent), paths: NoPaths())
        // The iPhone's notifications come here by themselves.
        let desk = QuestionDesk(
            library: library, signer: AnswerSigner(keys: keys), cloud: NoCloud(), store: QuestionFile(folder: folder),
            notices: NoNotices())
        let glances = features.appGroup.map { _ in
            GlanceKeeper(store: GlanceFile(folder: folder)) { WidgetCenter.shared.reloadAllTimelines() }
        }
        return .ready(
            WatchAppModel(
                desk: desk, phone: PhoneSession(), glances: glances,
                introduce: { () async throws(KeyFailure) in
                    try WatchIntroduction(
                        name: WKInterfaceDevice.current().name, model: model,
                        keys: try await keys.forPairing(isFirst: false))
                },
                makeDemo: { try demo(agent: agent) }))
    }

    static func demo(agent: UserAgent) throws -> QuestionDesk {
        let mac = try DemoMac(name: String(localized: "Demo Mac"), agent: agent, confirm: refuse)
        return desk(of: mac)
    }

    static func desk(of mac: DemoMac) -> QuestionDesk {
        QuestionDesk(
            library: MacLibrary(store: DemoStore([mac.paired]), connector: mac, paths: NoPaths()), signer: mac.signer,
            cloud: NoCloud(), store: DemoQuestionStore(), notices: NoNotices())
    }

    static func refuse(_ reason: String) async throws { throw MacFailure.cannotConfirm }

    private static var agent: UserAgent {
        let device = WKInterfaceDevice.current()
        return UserAgent(
            appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0",
            model: model, system: "\(device.systemName) \(device.systemVersion)")
    }

    // As in Watch7,1.
    private static var model: String {
        var system = utsname()
        uname(&system)
        return withUnsafeBytes(of: &system.machine) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}

enum Device {
    // A product's name, the same in every language.
    static let name = "Apple Watch"
}
