import Foundation
import OSMatesMobileApplication
import OSMatesMobileDomain
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import OpenAPIRuntime

// The generated client in the app's words. The demo uses it too, over the fake Mac's transport.
public struct RemoteMacLink: MacLink {
    static let pageLimit = 100
    // A Mac that never ends its list doesn't keep the app reading.
    static let mostPages = 50
    static let longestPicture = 8 << 20

    private let client: Client
    private let session: PinnedSession?

    public init(client: Client) {
        self.client = client
        session = nil
    }

    init(client: Client, session: PinnedSession) {
        self.client = client
        self.session = session
    }

    private func call<Output>(_ body: () async throws -> Output) async throws(MacFailure) -> Output {
        do {
            return try await RemoteFailure.catching(body)
        } catch {
            throw MacFailure(error, on: session)
        }
    }

    public func details() async throws(MacFailure) -> MacDetails {
        MacDetails(try await call { try await client.getMac().ok.body.json })
    }

    public func machines() async throws(MacFailure) -> [MachineSummary] {
        var machines: [MachineSummary] = []
        var cursor: String?
        for _ in 0..<Self.mostPages {
            let page = try await call { [cursor] in
                try await client.listMachines(query: .init(limit: Self.pageLimit, cursor: cursor)).ok.body.json
            }
            machines += page.items.map(MachineSummary.init)
            cursor = page.nextCursor
            if cursor == nil { break }
        }
        return machines
    }

    public func machine(_ id: String) async throws(MacFailure) -> MachineDetails {
        MachineDetails(try await call { try await client.getMachine(path: .init(machineId: id)).ok.body.json })
    }

    public func usage(of machineID: String) async throws(MacFailure) -> MachineUsage {
        let usage = try await call { try await client.getMachineUsage(path: .init(machineId: machineID)).ok.body.json }
        return MachineUsage(
            diskBytes: usage.diskBytes, usedBytes: usage.usedBytes, snapshotBytes: usage.snapshotBytes)
    }

    public func picture(
        of machineID: String, unlessTagged tag: String?
    ) async throws(MacFailure) -> MachinePicture? {
        try await call {
            let answer = try await client.getMachinePicture(
                path: .init(machineId: machineID), headers: .init(ifNoneMatch: tag))
            if case .notModified = answer { return nil }
            let picture = try answer.ok
            return MachinePicture(
                png: try await Data(collecting: picture.body.png, upTo: Self.longestPicture),
                tag: picture.headers.eTag)
        }
    }

    public func removeThisDevice() async throws(MacFailure) {
        try await call { _ = try await client.removeDevice().noContent }
    }

    public func events(after id: String?) -> AsyncThrowingStream<MacEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await call {
                        let stream = try await client.streamEvents(headers: .init(lastEventID: id))
                            .ok.body.textEventStream
                            .asDecodedServerSentEventsWithJSONData(of: Components.Schemas.Event.self)
                        for try await event in stream { continuation.yield(MacEvent(event)) }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func close() { session?.close() }
}

extension MacEvent {
    init(_ event: ServerSentEventWithJSONData<Components.Schemas.Event>) {
        let change: Change =
            switch event.event.flatMap(Components.Schemas.EventKind.Value1Payload.init(rawValue:)) {
            case .caughtUp: .caughtUp
            case .resync: .resync
            case .stopping: .stopping
            case .macChanged: .mac
            case .machineCreated, .machineDeleted, .machineChanged: .machine(event.data?.machineId)
            case .heartbeat, .creationChanged, .questionChanged, .jobChanged, nil: .nothing
            }
        self.init(id: event.id, change: change)
    }
}
