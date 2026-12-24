import CryptoKit
import Foundation
import OSMatesDomain
import Synchronization

// Who may use the remote API and what each request needs first. It holds the Mac's keys towards devices, the devices, the
// person's window and question, and the requests under way (docs/remote-protocol.md sections 2 to 8, 13). The passkeys of
// browsers are RemoteSessions' (ADR-0278).
public actor DeviceAccess: PairedDeviceService, DeviceCallService {
    public struct Timing: Sendable {
        // How often a wait for a change looks again.
        public var poll: Duration

        public init(poll: Duration = .milliseconds(100)) {
            self.poll = poll
        }
    }

    // What this Mac says of itself.
    public struct Surroundings: Sendable {
        public var name: @Sendable () -> String
        // Without `.local`.
        public var localName: @Sendable () -> String
        public var outline: @Sendable () async -> MacOutline
        public var interfaces: @Sendable () -> [HostInterfaceRange]
        // The interfaces of the Mac's network services.
        public var services: @Sendable () -> Set<String>
        public var machineNetworks: @Sendable () -> [IPRange]

        public init(
            name: @escaping @Sendable () -> String, localName: @escaping @Sendable () -> String,
            outline: @escaping @Sendable () async -> MacOutline,
            interfaces: @escaping @Sendable () -> [HostInterfaceRange] = { [] },
            services: @escaping @Sendable () -> Set<String> = { [] },
            machineNetworks: @escaping @Sendable () -> [IPRange] = { [] }
        ) {
            self.name = name
            self.localName = localName
            self.outline = outline
            self.interfaces = interfaces
            self.services = services
            self.machineNetworks = machineNetworks
        }
    }

    // A request that passed and hasn't ended.
    struct Running {
        var device: DeviceReference
        var address: String
        var operation: String
        var machine: String?
        var isConfirmed: Bool
        // A request changes its device, or opens its screen, once.
        var isSpent = false
        var fingerprint: Data
        var ticket: AuditTicket?
        // What came to light while it ran, for the end of its line.
        var detail: [String: AuditValue] = [:]
        // With an Idempotency-Key.
        var attempt: DeviceAttempt?
    }

    let store: any PairedDeviceStore
    let keyStore: any MacRemoteKeyStore
    let audit: any AuditRecorder
    let surroundings: Surroundings
    let timing: Timing
    let now: @Sendable () -> Date
    // Brings the app to ask the person.
    let presentQuestion: @Sendable () async -> Void
    // Who asks and whose answer counted first. Nil without agents, as in a test of something else.
    let agents: AgentAccess?
    var ledger = QuestionLedger()
    var cloudAccount = CloudAccount.unavailable
    // Why copies and answers don't get through, though there is an account.
    var cloudFailure: CloudFailure?
    private let handlers = Mutex(Handlers())
    // Counts what the helper and the app follow.
    private let revisions = Mutex<UInt64>(1)
    private var loaded: PairedDeviceBook?
    // Set while the helper serves the remote API.
    var listener: (report: DeviceListenerReport, keys: MacRemoteKeys)?
    // Whether the person has This Network on. A helper that starts again leaves it so.
    var isOn = false
    // For iCloud while no helper serves.
    var keptKeys: MacRemoteKeys?
    var desk = DevicePairingDesk()
    var nonces = DeviceNonces()
    var running: [UUID: Running] = [:]
    var connections: [UUID: AuditActor] = [:]
    var confirmations = BrowserConfirmations()
    // Those that may sign in now, as RemoteSessions last said.
    let passkeys = Mutex<[RemoteDeviceID: Passkey]>([:])
    private var expiry: Task<Void, Never>?

    public init(
        store: any PairedDeviceStore, keys: any MacRemoteKeyStore, audit: any AuditRecorder,
        surroundings: Surroundings, timing: Timing = Timing(), now: @escaping @Sendable () -> Date = { .now },
        agents: AgentAccess? = nil, presentQuestion: @escaping @Sendable () async -> Void = {}
    ) {
        self.store = store
        keyStore = keys
        self.audit = audit
        self.surroundings = surroundings
        self.timing = timing
        self.now = now
        self.agents = agents
        self.presentQuestion = presentQuestion
    }

    private struct Handlers {
        var cloudCopiesChanged: @Sendable () -> Void = {}
        var questionChanged: @Sendable (String) -> Void = { _ in }
        var removed: [@Sendable (RemoteDeviceID) -> Void] = []
        var stopped: @Sendable () -> Void = {}
        var signed: @Sendable (RemoteDeviceID, UInt32) async throws -> Void = { _, _ in }
    }

    // Called when iCloud's copies of the questions may no longer be what they should.
    public nonisolated func whenCloudCopiesChange(_ handler: @escaping @Sendable () -> Void) {
        handlers.withLock { $0.cloudCopiesChanged = handler }
    }

    nonisolated func cloudCopiesChanged() {
        let changed = handlers.withLock { $0.cloudCopiesChanged }
        changed()
    }

    // Called for each question that came or closed, by the ID devices know it as.
    public nonisolated func whenQuestionChanges(_ handler: @escaping @Sendable (String) -> Void) {
        handlers.withLock { $0.questionChanged = handler }
    }

    nonisolated func questionsChanged(_ ids: [String]) {
        let changed = handlers.withLock { $0.questionChanged }
        for id in ids { changed(id) }
    }

    // Called for each device that is removed, whose agents' sessions, grants and SSH keys go with it.
    nonisolated func whenRemoved(_ handler: @escaping @Sendable (RemoteDeviceID) -> Void) {
        handlers.withLock { $0.removed.append(handler) }
    }

    // Called when the helper went with everything it carried.
    nonisolated func whenStopped(_ handler: @escaping @Sendable () -> Void) {
        handlers.withLock { $0.stopped = handler }
    }

    // Called with a passkey's counter after each confirmation, and throws when it didn't rise.
    nonisolated func whenPasskeySigns(_ handler: @escaping @Sendable (RemoteDeviceID, UInt32) async throws -> Void) {
        handlers.withLock { $0.signed = handler }
    }

    func passkeySigned(_ passkey: RemoteDeviceID, count: UInt32) async throws {
        let signed = handlers.withLock { $0.signed }
        try await signed(passkey, count)
    }

    func forget(_ device: RemoteDeviceID) {
        nonces.forget(device)
        confirmations.forget(device)
        desk.forget(device)
        ledger.forget(device)
        try? store.removeAttempts(of: device)
        for removed in handlers.withLock({ $0.removed }) { removed(device) }
    }

    // MARK: - What others follow

    // Read before the state it stands for, so that a change in between is only told twice.
    nonisolated var revision: UInt64 { revisions.withLock { $0 } }

    func changed() {
        revisions.withLock { $0 += 1 }
        followExpiry()
        cloudCopiesChanged()
    }

    // A window and a question end by the clock alone.
    private func followExpiry() {
        expiry?.cancel()
        let now = now()
        let ends = [desk.window(at: now)?.end, desk.request?.expiresAt].compactMap(\.self)
        guard let end = ends.filter({ $0 > now }).min() else { return }
        expiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, end.timeIntervalSince(now))))
            guard !Task.isCancelled else { return }
            await self?.changed()
        }
    }

    func listenerState() throws -> DeviceListenerState {
        guard let listener else { return DeviceListenerState() }
        let now = now()
        let book = try book()
        return DeviceListenerState(
            macID: listener.keys.macID,
            devices: book.devices.map { .init(id: $0.id, fingerprint: $0.fingerprint, kind: $0.kind) },
            removed: book.removed, windowUntil: desk.window(at: now)?.end,
            pairing: desk.request.map {
                .init(fingerprint: $0.caller.key.fingerprint, expiresAt: $0.expiresAt)
            })
    }

    func turned(on: Bool) {
        guard isOn != on else { return }
        isOn = on
        changed()
    }

    // The helper went, or This Network was turned off. What it had under way may have been done or not.
    func stopped() async {
        if listener != nil {
            listener = nil
            desk = DevicePairingDesk()
            changed()
            handlers.withLock { $0.stopped }()
        }
        await dropCallers { !$0.isPasskey }
    }

    func dropCallers(where isGone: (RemoteDeviceID) -> Bool) async {
        running = running.filter { !isGone($0.value.device.id) }
        let ended = connections.filter { $0.value.session.flatMap(RemoteDeviceID.init).map(isGone) ?? true }
        for id in ended.keys { connections[id] = nil }
        for actor in ended.values {
            await audit.session(actor, opened: false, detail: Self.connectionDetail(of: actor))
        }
    }

    func isPaired(_ device: RemoteDeviceID) -> Bool {
        device.isPasskey ? passkey(device) != nil : (try? book())?.device(device) != nil
    }

    func reference(_ device: RemoteDeviceID) throws -> DeviceReference {
        if device.isPasskey {
            guard let passkey = passkey(device) else {
                throw ServiceError.deviceNotAllowed("its passkey was removed from this Mac")
            }
            return passkey.reference
        }
        guard let device = try book().device(device) else {
            throw ServiceError.deviceNotAllowed("it isn't paired with this Mac")
        }
        return device.reference
    }

    // A Mac of the remote API, whose agents may open sessions. Read as stored, so that it needs no turn of this actor.
    nonisolated func pairedMac(_ id: RemoteDeviceID) -> PairedMac? {
        guard let device = try? store.load().device(id), device.kind == .mac else { return nil }
        return PairedMac(
            id: device.id, name: device.name, fingerprint: device.fingerprint, pairedAt: device.pairedAt,
            lastSeenAt: device.lastUsedAt)
    }

    // MARK: - The devices

    func book() throws -> PairedDeviceBook {
        if let loaded { return loaded }
        do {
            let book = try store.load()
            loaded = book
            return book
        } catch {
            throw ServiceError.storageFailed("Remote's devices cannot be read: \(error)")
        }
    }

    func changeBook<Result>(_ body: (inout PairedDeviceBook) -> Result) throws -> Result {
        var changed = try book()
        let result = body(&changed)
        do {
            try store.save(changed)
        } catch {
            throw ServiceError.storageFailed("Remote's devices cannot be saved: \(error)")
        }
        loaded = changed
        return result
    }

    // MARK: - The person's

    public func pairedDevicesStatus(after sequence: UInt64?, waiting wait: Duration) async throws
        -> PairedDevicesStatus
    {
        let deadline = ContinuousClock.now + wait
        while let sequence, revision == sequence, ContinuousClock.now < deadline {
            try await Task.sleep(for: timing.poll)
        }
        return try status()
    }

    private func status() throws -> PairedDevicesStatus {
        let sequence = revision
        let now = now()
        return PairedDevicesStatus(
            sequence: sequence, isServed: listener != nil, devices: try book().devices,
            window: desk.window(at: now).map { window in
                let link: DevicePairingLink? =
                    if case .scan(let secret) = window.kind { link(secret) } else { nil }
                return .init(
                    method: window.kind.method, expiresAt: window.end, link: link, addresses: addresses(),
                    attemptsLeft: desk.attemptsLeft)
            },
            question: desk.question(at: now).map { request in
                // `again` keeps the name and kind the person knows the device by.
                let known = request.asked.method == .again ? loaded?.device(request.caller.key.id) : nil
                return .init(
                    id: request.id, name: known?.name ?? request.asked.name, kind: known?.kind ?? request.asked.kind,
                    model: known?.model ?? request.asked.model, address: request.caller.address,
                    digits: request.digits, expiresAt: request.expiresAt)
            })
    }

    private func link(_ secret: Data) -> DevicePairingLink? {
        listener.flatMap {
            DevicePairingLink(
                name: DeviceName.own(surroundings.name()), mac: $0.report.key, secret: secret, addresses: addresses())
        }
    }

    func addresses() -> [ReachableAddress] {
        guard let listener else { return [] }
        return ReachableAddress.list(
            localName: surroundings.localName(), interfaces: surroundings.interfaces(),
            services: surroundings.services(), machineNetworks: surroundings.machineNetworks(),
            port: listener.report.port)
    }

    public func openDeviceWindow(_ method: DevicePairingMethod) async throws -> PairedDevicesStatus {
        guard listener != nil else {
            throw ServiceError.remoteUnavailable("This Network isn't on: turn it on before you add a device")
        }
        switch method {
        case .scan: desk.open(.scan(secret: Self.random()), at: now())
        case .compare: desk.open(.compare, at: now())
        case .again: throw ServiceError.invalidInput("A device that is paired asks for its new keys by itself.")
        }
        changed()
        return try status()
    }

    public func closeDeviceWindow() async throws {
        desk.close()
        changed()
    }

    public func answerDevicePairing(_ id: UUID, allow: Bool) async throws -> DevicePairingAnswer {
        let at = now()
        var answered = desk
        guard let request = answered.answer(id, allows: allow, at: at) else {
            throw ServiceError.invalidInput("The device no longer asks.")
        }
        if allow { try keep(request, at: at) }
        desk = answered
        changed()
        return DevicePairingAnswer(request, isAllowed: allow)
    }

    private func keep(_ request: DevicePairingDesk.Request, at now: Date) throws {
        let id = request.caller.key.id
        let asked = request.asked
        // Whatever it was asked to confirm, it was asked with the old key.
        nonces.forget(id)
        try changeBook { book in
            guard asked.method == .again else {
                book.add(
                    PairedDevice(
                        id: id, name: asked.name, kind: asked.kind, model: asked.model,
                        fingerprint: request.caller.key.fingerprint, keys: asked.keys, pairedAt: now))
                return
            }
            book.change(id) { $0.keys = asked.keys }
        }
        // Its questions are signed and sealed anew.
        ledger.forget(id)
    }

    public func removePairedDevice(_ id: RemoteDeviceID) async throws -> DeviceReference {
        let reference = try reference(id)
        try remove(id)
        return reference
    }

    func remove(_ id: RemoteDeviceID) throws {
        let gone = try changeBook { $0.remove(id) }
        for device in gone { forget(device.id) }
        changed()
    }

    // The Mac has a new TLS key, which none of them takes, so none is left to be told that it was removed. An open
    // window's code and digits were made with the old one.
    func removeAll() throws -> [DeviceReference] {
        let gone = try book().devices
        try changeBook { $0 = PairedDeviceBook(terminalKeys: $0.terminalKeys) }
        nonces = DeviceNonces()
        desk = DevicePairingDesk()
        for device in gone { forget(device.id) }
        changed()
        return gone.map(\.reference)
    }

    static func random() -> Data { SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }

    static func connectionDetail(of caller: RemoteDeviceID?) -> [String: AuditValue] {
        ["route": AuditValue(caller?.isPasskey == true ? "web" : "api")]
    }

    static func connectionDetail(of actor: AuditActor) -> [String: AuditValue] {
        connectionDetail(of: actor.session.flatMap(RemoteDeviceID.init))
    }
}
