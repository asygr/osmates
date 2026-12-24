import Foundation
import OSMatesDomain
import Synchronization

// Who agents' sessions are, what the person granted their clients and the questions for the person, in osmatesd
// (ADR-0077, ADR-0282). A call that needs an answer gets its question at once, and waits for it with a call of its own.
public actor AgentAccess {
    public struct Timing: Sendable {
        // An app whose wait for questions ended this recently is taken to be back for the next.
        public var appWaiting: Duration
        // How often waits for questions and answers look again.
        public var poll: Duration

        public init(appWaiting: Duration = .seconds(5), poll: Duration = .milliseconds(100)) {
            self.appWaiting = appWaiting
            self.poll = poll
        }
    }

    private struct Refusal: Hashable {
        var client: String
        var target: PermissionTarget
    }

    private struct Question {
        var request: ApprovalRequest
        // The client's sessions that asked it, which one answer settles.
        var sessions: Set<AgentSessionID>
        // When it ends unless a call waits for it.
        var attendedUntil: Date
        // The Mac its agent runs on, when it isn't this one.
        var mac: DeviceReference?

        var isOpen: Bool { request.state == .pending }
    }

    // What a session started, which only it follows, feeds, signals and cancels, whichever connection asks (ADR-0143),
    // and the ids of the element reads it got, the last of each machine, which only it compares with (ADR-0142).
    private struct SessionWork {
        var processes: Set<String> = []
        var jobs: Set<JobID> = []
        var reads: [VirtualMachineID: [String]] = [:]
    }

    private struct Handlers {
        var ended: @Sendable (AgentSession) async -> Void = { _ in }
        var questionsChanged: @Sendable () -> Void = {}
    }

    private let store: any PermissionStore
    private let identities: any CodeIdentityReader
    private let processes: any ProcessMonitor
    private let presenter: any ApprovalPresenter
    private let files: any HostFileSystem
    private let library: MachineLibrary
    private let home: String
    // The signing identifier of OSMates' command-line tool, the only program that opens agents' sessions.
    private let commandLineIdentifier: String
    private let locator: ClientLocator
    private let timing: Timing
    private let now: @Sendable () -> Date
    private var loaded: PermissionBook?
    private var sessions: [AgentSessionID: AgentSession] = [:]
    private var work: [AgentSessionID: SessionWork] = [:]
    // In a struct: a Debug build re-wraps a closure that is a Mutex's whole value at each withLock.
    private let handlers = Mutex(Handlers())
    private var sessionGrants: [PermissionGrant] = []
    private var questions: [ApprovalID: Question] = [:]
    private var lastSequence: UInt64 = 0
    private var refusals: [Refusal: (summary: String, until: Date)] = [:]
    private var lastAppPoll: ContinuousClock.Instant?
    // The store's saves block on the drive inside the actor, so it runs on a queue, off the cooperative pool.
    private let queue = DispatchSerialQueue(label: "com.osmates.agent-access", qos: .userInitiated)

    public nonisolated var unownedExecutor: UnownedSerialExecutor {
        queue.asUnownedSerialExecutor()
    }

    // `loginShells` are the shells(5) the walk to a client passes (ADR-0143).
    public init(
        store: any PermissionStore, identities: any CodeIdentityReader, processes: any ProcessMonitor,
        presenter: any ApprovalPresenter, files: any HostFileSystem, library: MachineLibrary,
        commandLineIdentifier: String, loginShells: @escaping @Sendable () -> Set<String> = { [] },
        home: String = NSHomeDirectory(), timing: Timing = Timing(),
        now: @escaping @Sendable () -> Date = { .now }
    ) {
        self.store = store
        self.identities = identities
        self.processes = processes
        self.presenter = presenter
        self.files = files
        self.library = library
        self.home = home
        self.commandLineIdentifier = commandLineIdentifier
        locator = ClientLocator(processes: processes, identities: identities, loginShells: loginShells)
        self.timing = timing
        self.now = now
    }

    // Called once for each session that ends, after its grants and questions went: osmatesd closes its input, its
    // recordings and its trail records there. Set before any session can open, so none ends unseen.
    public nonisolated func whenSessionEnds(_ handler: @escaping @Sendable (AgentSession) async -> Void) {
        handlers.withLock { $0.ended = handler }
    }

    // Called each time a question comes, changes or ends, for the devices that have it too.
    public nonisolated func whenQuestionsChange(_ handler: @escaping @Sendable () -> Void) {
        handlers.withLock { $0.questionsChanged = handler }
    }

    private func book() throws -> PermissionBook {
        if let loaded { return loaded }
        do {
            let book = try store.load()
            loaded = book
            return book
        } catch {
            throw ServiceError.storageFailed(.storage(.notRead(.agentPermissions, FailureReason(error))))
        }
    }

    private func change(_ body: (inout PermissionBook) throws -> Void) throws {
        var book = try book()
        try body(&book)
        do {
            try store.save(book)
        } catch {
            throw ServiceError.storageFailed(.storage(.notSaved(.agentPermissions, FailureReason(error))))
        }
        loaded = book
    }

    // MARK: - Sessions

    // A restarted osmatesd learns it again from the same hello; the CLI's service vouches for the sender (ADR-0093).
    // `osmates mcp` is its own session; `osmates agent` finds its client's, which its first command opens and every
    // later one shares (ADR-0143). `isNew` is true for the hello that opened it.
    public func openSession(_ hello: AgentSessionHello) throws -> (session: AgentSession, isNew: Bool) {
        guard let caller = processes.owner(hello.processIdentifier) else {
            throw ServiceError.invalidInput(
                "Process \(hello.processIdentifier) does not run, so it opens no agent's session.")
        }
        guard identities.signature(of: caller)?.identifier == commandLineIdentifier else {
            throw ServiceError.invalidInput(
                "Process \(hello.processIdentifier) is not OSMates' command-line tool, so it opens no agent's session.")
        }
        let session: AgentSession
        switch hello.kind {
        case .mcp(let profile, let reportedName):
            if let open = sessions[.process(caller)] { return (open, false) }
            let client = locator.locate(from: caller, reportedName: reportedName).client
            session = AgentSession(
                id: .process(caller), client: client, profile: profile, transport: .mcp, startedAt: now())
        case .command:
            let (client, found) = locator.locate(from: caller)
            guard let process = found, sessions[.process(process)].map({ $0.transport == .command }) ?? true else {
                throw ServiceError.notPermitted(
                    PermissionDenial(operation: "an agent's session", reason: .unidentifiedClient))
            }
            if let open = sessions[.process(process)] { return (open, false) }
            session = AgentSession(
                id: .process(process), client: client, profile: .full, transport: .command, startedAt: now())
        }
        try change { $0.saw(session.client, at: now()) }
        sessions[session.id] = session
        if let process = session.id.process {
            processes.watch(process) { [weak self] in
                Task { await self?.endSession(session.id) }
            }
        }
        return (session, true)
    }

    // Ends when RemoteSessions says (ADR-0150 point 9): a token's client over HTTP, or a paired Mac's client from its
    // `osmates mcp --mac` (ADR-0151 point 6).
    public func openRemoteSession(
        _ id: RemoteSessionID, client: AgentClient, profile: AgentProfile, transport: AgentSession.Transport,
        origin: RemoteOrigin, reportedName: String?
    ) throws -> AgentSession {
        if let open = sessions[.remote(id)] { return open }
        var client = client
        if let reportedName {
            client.reportedName = GuestText.printable(reportedName)
        }
        let session = AgentSession(
            id: .remote(id), client: client, profile: profile, transport: transport, startedAt: now(), remote: origin)
        try change { $0.saw(client, at: now()) }
        sessions[session.id] = session
        return session
    }

    // An unpaired Mac's clients lose what the person granted them, and their refusals here.
    public func forgetClients(withKeyPrefix prefix: String) async {
        guard prefix.hasPrefix(AgentClient.remoteKeyPrefix), prefix.count > AgentClient.remoteKeyPrefix.count else {
            return
        }
        sessionGrants.removeAll { $0.clientKey.hasPrefix(prefix) }
        refusals = refusals.filter { !$0.key.client.hasPrefix(prefix) }
        try? change { book in
            book.grants.removeAll { $0.clientKey.hasPrefix(prefix) }
            book.clients.removeAll { $0.client.key.hasPrefix(prefix) }
            book.taken = book.taken.filter { !$0.key.hasPrefix(prefix) }
        }
    }

    // The program above `osmates mcp --mac`, found as for `osmates mcp`, which a paired Mac's session names; nil
    // unless the process runs and is OSMates' command-line tool (ADR-0151 point 6).
    public nonisolated func clientAbove(_ processIdentifier: Int32) -> AgentClient? {
        guard let process = processes.owner(processIdentifier),
            identities.signature(of: process)?.identifier == commandLineIdentifier
        else { return nil }
        return locator.locate(from: process, reportedName: nil).client
    }

    public func session(_ id: AgentSessionID) -> AgentSession? {
        sessions[id]
    }

    // The program above a command, found as for `osmates mcp` but for the audit trail only: nothing is saved and no
    // session opens (ADR-0098 point 3). Nil unless the process runs and is OSMates' command-line tool.
    public nonisolated func commandLineClient(_ processIdentifier: Int32) -> (
        process: MachineOwner, client: AgentClient
    )? {
        guard let process = processes.owner(processIdentifier),
            identities.signature(of: process)?.identifier == commandLineIdentifier
        else { return nil }
        return (process, locator.client(of: process, reportedName: nil))
    }

    // A process session ends with its process; a remote one when RemoteSessions ends it.
    public func endSession(_ id: AgentSessionID) async {
        guard let session = sessions.removeValue(forKey: id) else { return }
        work[id] = nil
        sessionGrants.removeAll { $0.session == id }
        for question in questions.keys where questions[question]?.sessions.remove(id) != nil {
            guard questions[question]?.sessions.isEmpty == true else { continue }
            questions[question]?.attendedUntil = now().addingTimeInterval(ApprovalRequest.unattended)
        }
        let ended = handlers.withLock { $0.ended }
        await ended(session)
    }

    // MARK: - What a session started

    // What a session that ended meanwhile started stays nobody's.
    public func started(_ process: String, on machine: VirtualMachineID, by session: AgentSession) {
        guard sessions[session.id] != nil else { return }
        work[session.id, default: SessionWork()].processes.insert("\(machine)/\(process)")
    }

    public func owns(_ process: String, on machine: VirtualMachineID, by session: AgentSession) -> Bool {
        work[session.id]?.processes.contains("\(machine)/\(process)") ?? false
    }

    public func started(_ job: JobID, by session: AgentSession) {
        guard sessions[session.id] != nil else { return }
        work[session.id, default: SessionWork()].jobs.insert(job)
    }

    public func owns(_ job: JobID, by session: AgentSession) -> Bool {
        work[session.id]?.jobs.contains(job) ?? false
    }

    public func received(read: String, on machine: VirtualMachineID, by session: AgentSession) {
        guard sessions[session.id] != nil else { return }
        var reads = work[session.id]?.reads[machine] ?? []
        reads.append(read)
        work[session.id, default: SessionWork()].reads[machine] = Array(reads.suffix(AccessibilityReadLimits.kept))
    }

    public func got(read: String, on machine: VirtualMachineID, by session: AgentSession) -> Bool {
        work[session.id]?.reads[machine]?.contains(read) ?? false
    }

    // MARK: - Authorizing an agent's operations

    // Throws the question asked now, one at a time, which the same call finds again. Returns the answers for this call
    // alone, which `use` takes once nothing else can refuse it.
    public func authorize(_ operations: [AgentOperation], for session: AgentSession) async throws -> Set<UUID> {
        for operation in operations {
            try await checkLimits(operation, of: session)
        }
        var seen: Set<ApprovalSubject> = []
        var once: Set<UUID> = []
        var missing: [ApprovalSubject] = []
        for operation in operations {
            for need in operation.needs where seen.insert(need).inserted {
                if let used = try await answers(to: need, for: session, on: operation.machine) {
                    once.formUnion(used)
                } else {
                    missing.append(need)
                }
            }
        }
        for need in missing {
            try checkRefusal(of: need, client: session.client.key)
        }
        guard let first = missing.first else { return once }
        throw ServiceError.approvalPending(try await ask(first, for: session))
    }

    // False when another call of the session used one first.
    public func use(_ once: Set<UUID>) -> Bool {
        let at = now()
        guard once.isSubset(of: sessionGrants.filter { !$0.isExpired(at: at) }.map(\.id)) else { return false }
        sessionGrants.removeAll { once.contains($0.id) }
        return true
    }

    private func checkLimits(_ operation: AgentOperation, of session: AgentSession) async throws {
        let denied: PermissionDenial.Reason? =
            if sessions[session.id] == nil {
                .sessionEnded
            } else if !session.profile.allows(operation.kind) {
                .profile(session.profile)
            } else if let machine = operation.machine, !AgentProfile.readOnly.allows(operation.kind),
                try await access(of: session.client.key, session: session.id, to: machine) == .viewOnly
            {
                .viewOnly
            } else {
                nil
            }
        guard let denied else { return }
        throw ServiceError.notPermitted(PermissionDenial(operation: Self.describe(operation), reason: denied))
    }

    private func checkRefusal(of subject: ApprovalSubject, client: String) throws {
        for target in subject.targets {
            guard let refusal = refusals[Refusal(client: client, target: target)], now() < refusal.until else {
                continue
            }
            throw ServiceError.approvalRefused(refusal.summary, until: refusal.until)
        }
    }

    // The answers for one call that `subject` uses up, none when a lasting yes covers it; nil when it must be asked.
    private func answers(
        to subject: ApprovalSubject, for session: AgentSession, on machine: MachineFacts?
    ) async throws -> Set<UUID>? {
        if case .machine = subject, let machine {
            return try await access(of: session.client.key, session: session.id, to: machine) == .asks ? nil : []
        }
        let held = try grants(of: session.client.key, session: session.id)
        var once: Set<UUID> = []
        for target in subject.targets {
            let covering = held.filter { $0.duration == .once ? $0.target == target : covers($0.target, target) }
            guard let grant = covering.first(where: { $0.duration != .once }) ?? covering.first else { return nil }
            if grant.duration == .once { once.insert(grant.id) }
        }
        return once
    }

    // A folder's yes covers what is in it, the same way only.
    private func covers(_ held: PermissionTarget, _ asked: PermissionTarget) -> Bool {
        if case (.folder(let outer, let given), .folder(let inner, let wanted)) = (held, asked) {
            // What is not there yet lies where its nearest folder does.
            return given == wanted && files.contains(outer, (try? files.resolve(inner))?.existing ?? inner)
        }
        if case (.usb(let machine, let device), .usb(let other, let wanted)) = (held, asked) {
            return machine == other
                && (device == wanted
                    || device == USBDeviceSelector(vendorID: wanted.vendorID, productID: wanted.productID))
        }
        return held == asked
    }

    // MARK: - What a client holds

    // `session` nil counts the grants of every session of the client.
    private func grants(of client: String, session: AgentSessionID?) throws -> [PermissionGrant] {
        let at = now()
        return (try book().grants + sessionGrants.filter { session == nil || $0.session == session })
            .filter { $0.clientKey == client && !$0.isExpired(at: at) }
    }

    // `shares` are those of the clone that borrows the access to `machine`.
    private func access(
        of client: String, session: AgentSessionID?, to machine: MachineFacts, shares: [SharedFolder]? = nil,
        depth: Int = 0
    ) async throws -> MachineAccess {
        let shares = shares ?? machine.shares
        let grants = try grants(of: client, session: session)
        let given = grants.filter { $0.target == .machine(machine.id) }
        if given.contains(where: \.viewOnly) { return .viewOnly }
        if given.contains(where: { grant in shares.allSatisfy(grant.covers) }) { return .use }
        guard try book().taken[client]?.contains(machine.id) != true else { return .asks }
        if machine.creator == client {
            return shares.isEmpty && grants.contains { $0.target == .newMachines } ? .use : .asks
        }
        // A clone the person made for a trajectory run lends every client its access to the source (ADR-0203).
        guard machine.sharesOriginAccess, depth < 8, let origin = machine.origin,
            let source = await library.machine(id: origin)
        else { return .asks }
        return try await access(
            of: client, session: session, to: MachineFacts(source), shares: shares, depth: depth + 1)
    }

    // Who may use the machine now (ADR-0243).
    public func agents(reaching machine: MachineFacts) async -> [MachineReach.Agent] {
        var reaching: [MachineReach.Agent] = []
        for known in (try? knownClients()) ?? [] where known.client.kind != .guest {
            let access = (try? await access(of: known.client.key, session: nil, to: machine)) ?? .asks
            guard access != .asks else { continue }
            reaching.append(MachineReach.Agent(client: known.client.displayName, viewOnly: access == .viewOnly))
        }
        return reaching.sorted { $0.client.localizedStandardCompare($1.client) == .orderedAscending }
    }

    // Without asking anyone; a session that ended has nothing.
    public func machineAccess(for session: AgentSession, on machines: [MachineFacts]) async throws
        -> [VirtualMachineID: MachineAccess]
    {
        guard sessions[session.id] != nil else { return [:] }
        var found: [VirtualMachineID: MachineAccess] = [:]
        for machine in machines {
            found[machine.id] = try await access(of: session.client.key, session: session.id, to: machine)
        }
        return found
    }

    // MARK: - Questions

    // One open question per client and what it asks, which its sessions share. One about the same that asks it
    // otherwise, as after a rename or a new share, takes the place of the earlier.
    private func ask(_ subject: ApprovalSubject, for session: AgentSession) async throws -> ApprovalTicket {
        expireQuestions()
        let at = now()
        let attendedUntil = at.addingTimeInterval(ApprovalRequest.unattended)
        let targets = Set(subject.targets)
        for (id, question) in questions
        where question.isOpen && question.request.client.key == session.client.key
            && !targets.isDisjoint(with: question.request.subject.targets)
        {
            if question.request.subject == subject {
                questions[id]?.sessions.insert(session.id)
                questions[id]?.attendedUntil = max(question.attendedUntil, attendedUntil)
                return question.request.ticket
            }
            end(id, .replaced)
        }
        guard questions.values.count(where: \.isOpen) < RemoteQuestion.mostPending else {
            throw ServiceError.invalidInput(
                "\(RemoteQuestion.mostPending) questions wait for the person already. Ask again once some are answered."
            )
        }
        let request = ApprovalRequest(sequence: 0, client: session.client, subject: subject, createdAt: at)
        questions[request.id] = Question(
            request: request, sessions: [session.id], attendedUntil: attendedUntil, mac: session.remote?.device)
        moved(request.id)
        await openAppUnlessWaiting()
        return request.ticket
    }

    // One that quit meanwhile comes back while a call waits.
    private func openAppUnlessWaiting() async {
        guard lastAppPoll.map({ ContinuousClock.now - $0 >= timing.appWaiting }) ?? true else { return }
        lastAppPoll = .now
        await presenter.openApp()
    }

    // Answered questions stay a while for the sessions that wait for them.
    private func expireQuestions() {
        let at = now()
        for (id, question) in questions
        where question.isOpen && at >= min(question.request.expiresAt, question.attendedUntil) {
            end(id, at >= question.request.expiresAt ? .expired : .withdrawn)
        }
        questions = questions.filter {
            $0.value.isOpen || at < $0.value.request.expiresAt.addingTimeInterval(ApprovalRequest.lifetime)
        }
    }

    // The app's long poll: questions after `sequence`, open or answered since.
    public func approvals(after sequence: UInt64?, waiting wait: Duration) async throws -> [ApprovalRequest] {
        guard wait >= .zero, wait <= .seconds(30) else {
            throw ServiceError.invalidInput("A wait for questions lasts at most 30 seconds.")
        }
        let deadline = ContinuousClock.now + wait
        while true {
            lastAppPoll = .now
            expireQuestions()
            let found = questions.values.map(\.request).filter { $0.sequence > (sequence ?? 0) }
                .sorted { $0.sequence < $1.sequence }
            if !found.isEmpty || ContinuousClock.now >= deadline {
                return found
            }
            try await Task.sleep(for: timing.poll)
        }
    }

    // Past the poll's sequence, so that every app and device sees it end.
    private func moved(_ id: ApprovalID) {
        lastSequence += 1
        questions[id]?.request.sequence = lastSequence
        let changed = handlers.withLock { $0.questionsChanged }
        changed()
    }

    private func end(
        _ id: ApprovalID, _ reason: ApprovalClosing.Reason, by device: DeviceReference? = nil,
        decision: RemoteDecision? = nil, digest: String? = nil
    ) {
        questions[id]?.request.close(
            ApprovalClosing(reason: reason, at: now(), by: device, decision: decision, digest: digest))
        moved(id)
    }

    // The questions there are for the person's devices, by the sequence they stand at.
    public func askedQuestions() -> (sequence: UInt64, questions: [AskedQuestion]) {
        expireQuestions()
        return (
            lastSequence,
            questions.values.sorted { $0.request.createdAt < $1.request.createdAt }
                .map { AskedQuestion($0.request, mac: $0.mac) }
        )
    }

    // The first answer counts, whether this Mac's window, a browser or a device of the person's gives it.
    public func answer(
        _ id: ApprovalID, with answer: ApprovalAnswer, by device: DeviceReference? = nil, digest: String? = nil
    ) async throws {
        expireQuestions()
        guard let question = questions[id] else { throw ServiceError.invalidInput("There is no question \(id).") }
        let request = question.request
        guard question.isOpen else {
            let place = request.closing?.by.map { " on \(GuestText.quoted($0.name))" } ?? ""
            throw ServiceError.invalidInput("Question \(id) is \(request.state.rawValue) already\(place).")
        }
        let decision = RemoteDecision(answer)
        switch answer {
        case .deny:
            let until = now().addingTimeInterval(ApprovalRequest.refusalHold)
            for target in request.subject.targets {
                refusals[Refusal(client: request.client.key, target: target)] = (request.title(in: .english), until)
            }
            end(id, .denied, by: device, decision: decision, digest: digest)
        case .allow(let duration):
            guard request.durations.contains(duration) else {
                throw ServiceError.invalidInput("Question \(id) does not offer \(duration.rawValue).")
            }
            try allow(question, for: duration)
            end(id, .allowed, by: device, decision: decision, digest: digest)
            await settle(request.client)
        }
    }

    private func allow(_ question: Question, for duration: GrantDuration) throws {
        let (client, subject, at) = (question.request.client, question.request.subject, now())
        var shares: [SharedFolder] = []
        if case .machine(_, _, let shown) = subject { shares = shown }
        // An answer for a session is each asking session's.
        let sessions: [AgentSessionID?] = duration > .session ? [nil] : Array(question.sessions)
        var given: [PermissionGrant] = []
        for target in subject.targets {
            for session in sessions {
                given.append(
                    try worded { () throws(AgentAccessError) in
                        try PermissionGrant(
                            to: client, on: target, shares: shares, for: duration, session: session, at: at)
                    })
            }
        }
        try add(given)
    }

    // Each takes the place of the client's grant on its target.
    private func add(_ given: [PermissionGrant]) throws {
        let replaced = { (grant: PermissionGrant) in
            given.contains {
                $0.clientKey == grant.clientKey && $0.target == grant.target && $0.session == grant.session
            }
        }
        let lasting = given.filter { $0.session == nil }
        if !lasting.isEmpty {
            try change { book in
                book.grants.removeAll(where: replaced)
                book.grants += lasting
            }
        }
        sessionGrants.removeAll(where: replaced)
        sessionGrants += given.filter { $0.session != nil }
    }

    private func worded<Value>(_ body: () throws(AgentAccessError) -> Value) throws -> Value {
        do {
            return try body()
        } catch {
            throw ServiceError.invalidInput(FailureReason(error))
        }
    }

    // True once the question is over, whichever way, for the asking call to run again. `keepingOpen` leaves it to the
    // person until it expires, once the client's own limit ends the call.
    public func waitForApproval(
        _ id: ApprovalID, for session: AgentSession, waiting wait: Duration, keepingOpen: Bool
    ) async throws -> Bool {
        guard questions[id]?.sessions.contains(session.id) == true else {
            throw ServiceError.invalidInput("There is no question \(id) of this session.")
        }
        let deadline = ContinuousClock.now + min(wait, .seconds(30))
        while true {
            expireQuestions()
            guard let question = questions[id], question.isOpen else { return true }
            questions[id]?.attendedUntil = max(
                question.attendedUntil,
                keepingOpen ? question.request.expiresAt : now().addingTimeInterval(ApprovalRequest.unattended))
            guard ContinuousClock.now < deadline else { return false }
            await openAppUnlessWaiting()
            try await Task.sleep(for: timing.poll)
        }
    }

    // MARK: - The person's view and changes

    // `machines` are the library's.
    public func permissions(machines: [MachineFacts] = []) async throws -> AgentPermissions {
        expireQuestions()
        var made: [MadeMachine] = []
        for machine in machines {
            guard let creator = machine.creator,
                try !grants(of: creator, session: nil).contains(where: { $0.target == .machine(machine.id) }),
                try await access(of: creator, session: nil, to: machine) == .use
            else { continue }
            made.append(MadeMachine(machine: machine.id, client: creator))
        }
        let at = now()
        return AgentPermissions(
            clients: try knownClients(),
            grants: (try book().grants + sessionGrants).filter { $0.duration != .once && !$0.isExpired(at: at) },
            questions: questions.values.filter(\.isOpen).map(\.request).sorted { $0.sequence < $1.sequence },
            made: made)
    }

    // The clients seen, and the unidentified programs of running sessions, which are never kept.
    private func knownClients() throws -> [KnownClient] {
        var known = try book().clients
        for session in sessions.values.sorted(by: { $0.startedAt < $1.startedAt })
        where session.client.kind == .unidentified && !known.contains(where: { $0.client.key == session.client.key }) {
            known.append(KnownClient(client: session.client, firstSeen: session.startedAt, lastSeen: session.startedAt))
        }
        return known
    }

    // The one client a grant names: by its key, by a name only one client has, or as the program at a path now, whose
    // signature osmatesd reads before the client's first call.
    private func client(_ reference: String) throws -> AgentClient {
        let known = try knownClients()
        if let found = known.first(where: { $0.client.key == reference }) { return found.client }
        if reference.hasPrefix("/") {
            let client = AgentClient(signature: try signature(ofExecutable: reference))
            try change { $0.saw(client, at: now()) }
            return client
        }
        let named = known.filter { $0.client.name == reference || $0.client.displayName == reference }
        guard named.count < 2 else {
            let keys = named.map { "\($0.client.key) (last seen \($0.lastSeen.formatted(.iso8601)))" }
            throw ServiceError.invalidInput(
                FailureReason(
                    "\(named.count) clients are called \(reference): \(keys.joined(separator: ", ")). Name one by its key "
                        + "or by the path of its executable."))
        }
        guard let found = named.first else { throw Self.unknown(reference) }
        return found.client
    }

    // Every client a revocation names: by its key, every client with the name, or the program at a path now with every
    // build seen there before, as an ad hoc program gets a new key with each.
    private func clients(_ reference: String) throws -> [AgentClient] {
        let known = try knownClients().map(\.client)
        if let found = known.first(where: { $0.key == reference }) { return [found] }
        guard reference.hasPrefix("/") else {
            let named = known.filter { $0.name == reference || $0.displayName == reference }
            guard !named.isEmpty else { throw Self.unknown(reference) }
            return named
        }
        let earlier = known.filter { $0.executable == reference }
        do {
            let current = AgentClient(signature: try signature(ofExecutable: reference))
            return [current] + earlier.filter { $0.key != current.key }
        } catch  where !earlier.isEmpty {
            return earlier
        }
    }

    private func signature(ofExecutable path: String) throws -> CodeSignature {
        do {
            return try identities.signature(ofExecutable: path)
        } catch {
            throw ServiceError.invalidInput("\(path) cannot be read as a program: \(error)")
        }
    }

    private static func unknown(_ reference: String) -> ServiceError {
        .invalidInput("OSMates has not seen a client called \(reference). Name it by the path of its executable.")
    }

    // Whether the person lets programs in the machine ask for its snapshots, reverts and restarts (ADR-0131).
    public func guestAllowed(on machine: VirtualMachineID) -> Bool {
        let held = try? grants(of: AgentClient.guestKeyPrefix + machine.description, session: nil)
        return held?.contains { $0.target == .machine(machine) } ?? false
    }

    // `machine` is the one the request names, whose shares are part of the yes.
    public func grant(_ request: GrantRequest, on machine: MachineFacts? = nil) async throws -> PermissionGrant {
        let client: AgentClient
        if request.client == GuestClient.name, let machine {
            client = AgentClient.guest(of: machine.id, named: machine.name)
            try change { $0.saw(client, at: now()) }
        } else {
            client = try self.client(request.client)
        }
        var target = request.target
        if case .folder(let path, let access) = target {
            guard let resolved = try? files.resolve(path).path, (try? files.item(at: resolved))?.kind == .folder else {
                throw ServiceError.invalidInput("There is no folder \(path) on this Mac.")
            }
            target = .folder(path: resolved, access: access)
        }
        let isMachine = machine.map { target == .machine($0.id) } ?? false
        let grant = try worded { () throws(AgentAccessError) in
            try PermissionGrant(
                to: client, on: target, viewOnly: request.viewOnly && isMachine,
                shares: isMachine ? machine?.shares ?? [] : [], for: request.duration, at: now())
        }
        try add([grant])
        sessionGrants.removeAll { $0.clientKey == client.key && $0.target == target }
        refusals = refusals.filter { $0.key.client != client.key || !covers(target, $0.key.target) }
        await settle(client)
        return grant
    }

    // What a copy of `path` asks about: itself if it is a folder, else the folder it is in, or it alone where that
    // folder is wide.
    public nonisolated func place(of path: String, _ access: FolderAccess) throws -> ApprovalSubject {
        let resolved: ResolvedHostPath
        do {
            resolved = try files.resolve(path)
        } catch {
            throw ServiceError.invalidInput("\(path) on this Mac cannot be used: \(error)")
        }
        var folder = resolved.existing
        if resolved.missing.isEmpty, (try? files.item(at: folder))?.kind != .folder {
            folder = (folder as NSString).deletingLastPathComponent
        }
        let personal = PersonalFolders(
            home: files.volumePath((try? files.resolve(home))?.path ?? home), volumes: files.volumePath("/Volumes"))
        let real = files.volumePath(folder)
        let isWide = personal.isWide(real)
        if isWide, folder != resolved.path { return .file(path: resolved.path, access: access) }
        return .folder(path: folder, access: access, onlyOnce: isWide || personal.isHidden(real))
    }

    // A yes may answer the client's other open questions, which then need no answer of their own.
    private func settle(_ client: AgentClient) async {
        for (id, question) in questions where question.isOpen && question.request.client.key == client.key {
            var machine: MachineFacts?
            if case .machine(let named, let name, let shares) = question.request.subject {
                machine =
                    await library.machine(id: named).map { MachineFacts($0) }
                    ?? MachineFacts(id: named, name: name, shares: shares)
            }
            var isSettled = true
            for session in question.sessions.compactMap({ sessions[$0] }) {
                let answers = try? await answers(to: question.request.subject, for: session, on: machine)
                isSettled = isSettled && answers?.isEmpty == true
            }
            if isSettled, questions[id]?.isOpen == true { end(id, .allowed) }
        }
    }

    // `guest` names the programs in the target machine, or in every one. A machine the client made goes too.
    public func revoke(_ request: RevokeRequest) throws -> Int {
        let keys: Set<String>
        if request.client == GuestClient.name {
            keys =
                if let target = request.target {
                    Set(target.machine.map { [AgentClient.guestKeyPrefix + $0.description] } ?? [])
                } else {
                    Set(try book().grants.map(\.clientKey).filter { $0.hasPrefix(AgentClient.guestKeyPrefix) })
                }
        } else {
            keys = Set(try clients(request.client).map(\.key))
        }
        var targets = request.target.map { [$0] }
        if case .folder(let path, let access)? = request.target, let resolved = try? files.resolve(path).path {
            targets?.append(.folder(path: resolved, access: access))
        }
        let revoked = { (grant: PermissionGrant) in
            keys.contains(grant.clientKey) && targets?.contains(grant.target) != false
        }
        let count = (try book().grants + sessionGrants).count { revoked($0) && $0.duration != .once }
        sessionGrants.removeAll(where: revoked)
        try change { book in
            book.grants.removeAll(where: revoked)
            if case .machine(let machine)? = request.target, request.client != GuestClient.name {
                for key in keys {
                    book.taken[key, default: []].insert(machine)
                }
            }
        }
        return count
    }

    // A deleted machine takes its grants and questions with it.
    public func machineDeleted(_ id: VirtualMachineID) throws {
        sessionGrants.removeAll { $0.target.machine == id }
        for (key, question) in questions where question.isOpen && question.request.subject.machine == id {
            end(key, .withdrawn)
        }
        try change { book in
            book.grants.removeAll { $0.target.machine == id }
            for key in book.taken.keys {
                book.taken[key]?.remove(id)
            }
            book.taken = book.taken.filter { !$0.value.isEmpty }
        }
    }

    // End Session and Undo: that client asks the person again before it uses the machine, also when it made it.
    public func sessionEnded(on machine: VirtualMachineID, client: String) throws {
        sessionGrants.removeAll { $0.clientKey == client && $0.target.machine == machine }
        try change { book in
            book.grants.removeAll { $0.clientKey == client && $0.target.machine == machine && !$0.viewOnly }
            book.taken[client, default: []].insert(machine)
        }
    }

    private static func describe(_ operation: AgentOperation) -> String {
        let what =
            switch operation.kind {
            case .observe: "seeing"
            case .readFiles: "reading files of"
            case .input: "typing into"
            case .execute: "running programs in"
            case .writeFiles: "writing files in"
            case .snapshot: "taking snapshots of"
            case .revert: "reverting"
            case .start: "starting"
            case .stop: "stopping"
            case .copy: "copying files between this Mac and"
            case .control: "taking the lease of"
            case .cancel: "cancelling jobs of"
            case .forward: "forwarding this Mac's ports to"
            case .create: "creating machines"
            case .clone: "cloning"
            case .run: "running throwaway clones of"
            case .delete: "deleting"
            case .growDisk: "growing the disk of"
            case .egress: "changing the network access of"
            case .usb: "attaching this Mac's USB devices to"
            case .rename: "renaming"
            }
        guard operation.kind != .create else { return what }
        return "\(what) \(operation.machine?.name ?? "machines")"
    }
}

// The person's side of permissions, for the app and the command line: grants, and the questions only
// the app answers.
public struct PersonAccess: AgentAccessService {
    let access: AgentAccess
    let supervisor: VirtualMachineSupervisor

    public init(_ access: AgentAccess, machines supervisor: VirtualMachineSupervisor) {
        self.access = access
        self.supervisor = supervisor
    }

    public func permissions() async throws -> AgentPermissions {
        let machines = try await supervisor.virtualMachines()
        var facts: [MachineFacts] = []
        for machine in machines {
            if let found = try? await supervisor.facts(of: machine.id) {
                facts.append(found)
            }
        }
        var permissions = try await access.permissions(machines: facts)
        for machine in machines {
            permissions.machineNames[machine.id] = machine.name
        }
        return permissions
    }

    public func grant(_ request: GrantRequest) async throws -> PermissionGrant {
        guard let machine = request.target.machine else { return try await access.grant(request) }
        if request.client == GuestClient.name {
            _ = try await supervisor.libraryMachineForGuest(named: machine.description)
        }
        return try await access.grant(request, on: try await supervisor.facts(of: machine))
    }

    public func revoke(_ request: RevokeRequest) async throws -> Int {
        try await access.revoke(request)
    }

    public func approvals(after sequence: UInt64?, waiting wait: Duration) async throws -> [ApprovalRequest] {
        try await access.approvals(after: sequence, waiting: wait)
    }

    public func answer(_ id: ApprovalID, with answer: ApprovalAnswer) async throws {
        try await access.answer(id, with: answer)
    }

    public func answer(_ id: ApprovalID, with answer: ApprovalAnswer, by device: DeviceReference) async throws {
        try await access.answer(id, with: answer, by: device)
    }

    public func waitForApproval(_ id: ApprovalID, waiting wait: Duration, keepingOpen: Bool) async throws -> Bool {
        throw ServiceError.invalidInput("Only the agent's session that asked waits for a question's answer.")
    }

    public func machineAccess() async throws -> [VirtualMachineID: MachineAccess] {
        throw ServiceError.invalidInput("The person has every machine; access is an agent's session's.")
    }
}
