import Foundation
import OSMatesApplication
import OSMatesDomain
import Observation

// Settings > Roaming: this Mac's stores with their Macs and the requests to join them, this Mac's own request while it
// waits, and the checkpoint at shutdown (ADR-0260 points 5, 7, 9 and 23). A secret or a recovery key goes to osmatesd
// as typed or made, and the model keeps neither.
@MainActor
@Observable
public final class RoamingSettingsModel {
    // A change that failed, which the pane's alert words as a RecoverableFailure (ADR-0104).
    public struct Failure: Identifiable, Sendable {
        public enum Action: Hashable, Sendable {
            case test, approve, removeMac, removeStore, checkJoin, checkpointAtShutdown
        }

        public let id = UUID()
        public var action: Action
        public var store: String?
        public var error: any Error
    }

    // This Mac's request to join a store, and the keys both Macs show for it.
    public struct JoinRequest: Hashable, Sendable {
        public var thisMac: RoamingDevice
        public var storeFingerprint: DeviceFingerprint

        public init(thisMac: RoamingDevice, storeFingerprint: DeviceFingerprint) {
            self.thisMac = thisMac
            self.storeFingerprint = storeFingerprint
        }
    }

    public struct Store: Identifiable, Sendable {
        public var summary: RoamingStoreSummary
        public var devices: RoamingDevices?
        public var request: JoinRequest?
        // Why its Macs couldn't be read.
        public var problem: (any Error)?

        public var id: String { summary.name }
    }

    // Nil until the first read answers.
    public private(set) var stores: [Store]?
    public private(set) var checkpointsAtShutdown: Bool?
    public private(set) var problem: (any Error)?
    public var failure: Failure?
    // The store whose Test Store passed last, until the next request to a store or the pane closes.
    public private(set) var passed: String?
    // The machines whose recovery key a roster change left as it was, which the pane says once.
    public var notResealed: [String] = []
    @ObservationIgnored let service: any RoamingService
    @ObservationIgnored private let status: @MainActor () async -> RoamingServiceStatus?

    public init(service: any RoamingService, status: @escaping @MainActor () async -> RoamingServiceStatus?) {
        self.service = service
        self.status = status
    }

    public func store(_ name: String) -> Store? {
        stores?.first { $0.id == name }
    }

    // The kept stores first, without the network; then each one's Macs, or this Mac's request where it waits.
    public func reload() async {
        passed = nil
        do {
            guard case .stores(let summaries) = try await service.roaming(.stores) else { return }
            var read: [Store] = []
            for summary in summaries {
                read.append(await self.read(summary))
            }
            stores = read
            problem = nil
        } catch {
            problem = error
        }
        checkpointsAtShutdown = await status()?.checkpointsAtShutdown ?? checkpointsAtShutdown
    }

    private func read(_ summary: RoamingStoreSummary) async -> Store {
        var store = Store(summary: summary)
        do {
            if !summary.joined, summary.requested {
                switch try await service.roaming(.join(store: summary.name, recoveryKey: nil)) {
                case .join(.requested(_, let thisMac, let fingerprint)):
                    store.request = JoinRequest(thisMac: thisMac, storeFingerprint: fingerprint)
                    return store
                case .join(.joined):
                    store.summary.joined = true
                default: return store
                }
            }
            guard store.summary.joined else { return store }
            if case .devices(let devices) = try await service.roaming(.devices(store: summary.name)) {
                store.devices = devices.first
            }
        } catch {
            store.problem = error
        }
        return store
    }

    public func setCheckpointsAtShutdown(_ on: Bool) async {
        do {
            _ = try await service.roaming(.setCheckpointAtShutdown(on))
            checkpointsAtShutdown = on
        } catch {
            failure = Failure(action: .checkpointAtShutdown, store: nil, error: error)
        }
    }

    public func test(_ store: String) async {
        if await change(.test, store, .testStore(store)) {
            passed = store
        }
    }

    public func close() {
        passed = nil
    }

    public func checkJoin(_ store: String) async {
        await change(.checkJoin, store, .join(store: store, recoveryKey: nil))
    }

    // The fingerprint the person was shown: osmatesd approves the request only while it still shows it.
    public func approve(_ request: RoamingDevice, in store: String) async {
        await change(
            .approve, store, .approve(device: request.device, store: store, fingerprint: request.fingerprint.hex))
    }

    public func remove(_ mac: RoamingDevice, from store: String) async {
        await change(.removeMac, store, .removeDevice(device: mac.device, store: store))
    }

    public func removeStore(_ store: String) async {
        await change(.removeStore, store, .removeStore(store))
    }

    // What a sheet sends, whose failure it shows in place; nil when it went through.
    public func send(_ request: RoamingRequest) async -> (any Error)? {
        passed = nil
        do {
            note(try await service.roaming(request))
            await reload()
            return nil
        } catch {
            return error
        }
    }

    @discardableResult
    private func change(_ action: Failure.Action, _ store: String, _ request: RoamingRequest) async -> Bool {
        guard let error = await send(request) else { return true }
        failure = Failure(action: action, store: store, error: error)
        await reload()
        return false
    }

    private func note(_ reply: RoamingReply) {
        switch reply {
        case .rosterChanged(let change), .join(.joined(let change)):
            notResealed = change.resealing.notResealed
        default: break
        }
    }
}
