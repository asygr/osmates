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
            case test, approve, removeMac, removeStore, askToJoin, checkJoin, checkpointAtShutdown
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
        // Where this Mac stands with a store it hasn't joined.
        public enum Joining: Hashable, Sendable {
            case notAsked, waiting
        }

        public var summary: RoamingStoreSummary
        public var devices: RoamingDevices?
        public var request: JoinRequest?
        // Why its Macs couldn't be read.
        public var problem: (any Error)?
        // What osmatesd found wrong with a store this Mac waits to join, such as a roster replaced meanwhile.
        public var waitingProblem: Explanation?

        public var id: String { summary.name }

        public var joining: Joining? {
            guard !summary.joined else { return nil }
            return summary.requested ? .waiting : .notAsked
        }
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

    // The kept stores first, without the network; then each one's Macs, or this Mac's request where it waits, read
    // with no edition: only Check Again sends the request again (ADR-0260 point 20).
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

    // A Mac that waits finds itself in the newest roster once approved, else its request among the store's.
    private func read(_ summary: RoamingStoreSummary) async -> Store {
        var store = Store(summary: summary)
        guard summary.joined || summary.requested else { return store }
        do {
            guard case .devices(let listed) = try await service.roaming(.devices(store: summary.name)),
                let devices = listed.first
            else { return store }
            if summary.joined || devices.macs.contains(where: { $0.device == devices.thisMac }) {
                store.summary.joined = true
                store.devices = devices
            } else {
                store.waitingProblem = devices.problem
                store.request = devices.requests.first { $0.device == devices.thisMac }.map {
                    JoinRequest(thisMac: $0, storeFingerprint: devices.fingerprint)
                }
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

    public func askToJoin(_ store: String) async {
        await change(.askToJoin, store, .join(store: store, recoveryKey: nil))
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
