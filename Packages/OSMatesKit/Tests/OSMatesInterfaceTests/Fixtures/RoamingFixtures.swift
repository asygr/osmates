import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesPresentation
import OSMatesTesting
import SwiftUI

@testable import OSMatesInterface

// Settings > Roaming over a scripted osmatesd: no store, a store with its Macs and a request to join, and one this Mac
// waits to join.
@MainActor
struct RoamingFixtures {
    let service = ScriptedRoamingService()
    let settings: RoamingSettingsModel

    static let storeKey = DeviceFingerprint(spki: Data("store".utf8))
    static let macKey = DeviceFingerprint(spki: Data("mac".utf8))
    static let requestKey = DeviceFingerprint(spki: Data("request".utf8))

    static func summary(_ name: String, joined: Bool = true, requested: Bool = false) throws -> RoamingStoreSummary {
        let endpoint = URL(string: "https://s3.eu-west-1.amazonaws.com") ?? URL(filePath: "/")
        let location = try RoamingStoreLocation(
            endpoint: endpoint, region: "eu-west-1", bucket: "machines", prefix: name)
        return RoamingStoreSummary(
            name: name, location: location, fingerprint: storeKey, roster: 2, joined: joined, requested: requested)
    }

    static let thisMac = RoamingDevice(device: "me", name: "Air", fingerprint: macKey, keyKind: .secureEnclave)
    static let request = RoamingDevice(device: "new", name: nil, fingerprint: requestKey, keyKind: .secureEnclave)

    init(stores: [RoamingStoreSummary] = [], requests: [RoamingDevice] = []) {
        settings = RoamingSettingsModel(service: service) {
            RoamingServiceStatus(checkpointsAtShutdown: true, stores: stores.count)
        }
        service.answer(.stores, with: .stores(stores))
        for store in stores where store.joined {
            let devices = RoamingDevices(
                store: store.name, fingerprint: Self.storeKey, roster: 2, thisMac: "me",
                macs: [
                    Self.thisMac,
                    RoamingDevice(device: "s", name: "Studio", fingerprint: Self.requestKey, keyKind: .software),
                ],
                requests: requests)
            service.answer(.devices(store: store.name), with: .devices([devices]))
        }
        for store in stores where !store.joined && store.requested {
            let devices = RoamingDevices(
                store: store.name, fingerprint: Self.storeKey, roster: 2, thisMac: "me",
                macs: [RoamingDevice(device: "s", name: "Studio", fingerprint: Self.requestKey, keyKind: .software)],
                requests: [Self.thisMac])
            service.answer(.devices(store: store.name), with: .devices([devices]))
        }
    }

    func pane() -> some View {
        RoamingSettingsView()
            .environment(settings)
    }
}
