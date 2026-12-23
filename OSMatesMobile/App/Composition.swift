import Foundation
import OSMatesMobileApplication
import OSMatesMobileClient
import OSMatesMobileDemo
import OSMatesMobileDevice
import OSMatesMobileDomain
import OSMatesMobilePresentation
import UIKit

// The one place that knows every adapter.
enum Composition {
    case ready(AppModel)
    case failed

    static func make() -> Composition {
        #if DEBUG
            if let scene = StagedScene.current { return .ready(scene.model(device: device, agent: agent)) }
        #endif
        guard
            let folder = try? FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        else { return .failed }
        let keys = EnclaveKeys(
            reason: String(localized: "Confirm this with your Mac", comment: "Beside Touch ID"))
        let library = MacLibrary(
            store: MacFile(folder: folder), connector: MacConnector(keys: keys, agent: agent), paths: PathMonitor())
        return .ready(
            AppModel(
                library: library, service: PairingClient(keys: keys, agent: agent), device: device,
                hasPasscode: { DeviceOwner.hasPasscode }, makeDemo: { try demo(agent: agent) }))
    }

    // Without a passcode the demo is refused as on a real Mac.
    static func confirmForDemo(_ reason: String) async throws {
        guard DeviceOwner.hasPasscode else { throw MacFailure.cannotConfirm }
        try await DeviceOwner.confirm(reason)
    }

    static func demo(agent: UserAgent) throws -> MacLibrary {
        let mac = try DemoMac(name: String(localized: "Demo Mac"), agent: agent, confirm: confirmForDemo)
        return MacLibrary(store: DemoStore([mac.paired]), connector: mac, paths: NoPaths())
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
