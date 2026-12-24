import Foundation
import OSMatesMobileApplication
import OSMatesMobileDomain
import OSMatesMobileQuestions
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import OSMatesScreenViewer
import OSMatesScreenWire
import OpenAPIRuntime

// The generated client in the app's words. The demo uses it too, over the fake Mac's transport.
public struct RemoteMacLink: MacLink {
    static let pageLimit = 100
    // A Mac that never ends its list doesn't keep the app reading.
    static let mostPages = 50
    static let longestPicture = 8 << 20
    static let longestClipboard = 16 << 20

    // Opens the socket at a ticket's path.
    public typealias SocketOpening =
        @Sendable (_ path: String, _ subprotocol: String) async throws -> any ScreenChannel

    let client: Client
    let reader: QuestionReader
    private let session: PinnedSession?
    private let openSocket: SocketOpening

    public init(client: Client, mac: PairedMac, openSocket: @escaping SocketOpening) {
        self.client = client
        reader = QuestionReader([mac])
        self.openSocket = openSocket
        session = nil
    }

    init(client: Client, mac: PairedMac, session: PinnedSession, address: MacAddress) {
        self.client = client
        reader = QuestionReader([mac])
        self.session = session
        openSocket = { path, subprotocol in
            guard path.hasPrefix("/"), let url = URL(string: "wss://\(address.text)\(path)"),
                url.host() == URL(string: "wss://\(address.text)")?.host()
            else { throw MacFailure.unreachable }
            return try await session.use { WebSocketChannel(session: $0, url: url, subprotocol: subprotocol) }
        }
    }

    func call<Output>(_ body: () async throws -> Output) async throws(MacFailure) -> Output {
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

    public func openScreen(of machineID: String) async throws(MacFailure) -> any ScreenChannel {
        let ticket = try await call { try await client.openView(path: .init(machineId: machineID)).created.body.json }
        // A Mac that speaks another version of it is newer than this app: this is the first.
        guard ticket._protocol == ScreenWire.subprotocol else { throw .appTooOld }
        return try await call { try await openSocket(ticket.path, ticket._protocol) }
    }

    public func openTerminal(
        of machineID: String, for publicKey: String
    ) async throws(MacFailure) -> TerminalRoute {
        let terminal = try await call {
            try await client.openTerminal(path: .init(machineId: machineID), body: .json(.init(publicKey: publicKey)))
                .created.body.json
        }
        let ticket = terminal.socket
        guard ticket._protocol == TerminalWire.subprotocol else { throw .appTooOld }
        return TerminalRoute(
            socket: try await call { try await openSocket(ticket.path, ticket._protocol) },
            userName: terminal.userName, hostName: terminal.hostName, hostKeys: terminal.hostKeys)
    }

    public func acceptHostKeys(
        _ fingerprints: [String], of machineID: String, key: OrderKey
    ) async throws(MacFailure) {
        try await call {
            _ = try await client.acceptHostKeys(
                path: .init(machineId: machineID), headers: .init(idempotencyKey: key.field),
                body: .json(.init(fingerprints: fingerprints))
            ).noContent
        }
    }

    public func takeControl(of machineID: String) async throws(MacFailure) {
        try await call { _ = try await client.takeControl(path: .init(machineId: machineID)).ok }
    }

    public func returnControl(of machineID: String) async throws(MacFailure) {
        try await call { _ = try await client.returnControl(path: .init(machineId: machineID)).ok }
    }

    public func clipboard(of machineID: String) async throws(MacFailure) -> String {
        try await call {
            let body = try await client.getClipboard(path: .init(machineId: machineID)).ok.body.plainText
            return try await String(collecting: body, upTo: Self.longestClipboard)
        }
    }

    public func setClipboard(of machineID: String, to text: String) async throws(MacFailure) {
        try await call {
            _ = try await client.setClipboard(
                path: .init(machineId: machineID), body: .plainText(HTTPBody(text))
            ).noContent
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
            case .jobChanged: .job(event.data?.jobId)
            case .creationChanged: .creation
            case .questionChanged: .question
            case .heartbeat, nil: .nothing
            }
        self.init(id: event.id, change: change)
    }
}
