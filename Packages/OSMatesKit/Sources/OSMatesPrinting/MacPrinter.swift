import Foundation
import OSMatesApplication
import OSMatesDomain

// The Mac's printer as a guest sees it: an IPP printer whose jobs wait for the person at the Mac's print panel, one at a
// time (ADR-0293).
public actor MacPrinter: GuestPrinting {
    public struct Timing: Sendable {
        public var head: Duration
        public var attributes: Duration
        // Between two pieces of a document.
        public var progress: Duration
        // From a job to its document, which the guest is told.
        public var document: Duration
        // From the answer to the end of the connection.
        public var farewell: Duration
        public var clock: any Clock<Duration>
        public var date: @Sendable () -> Date

        public init(
            head: Duration = .seconds(10), attributes: Duration = .seconds(30), progress: Duration = .seconds(60),
            document: Duration = .seconds(60), farewell: Duration = .seconds(10),
            clock: any Clock<Duration> = ContinuousClock(), date: @escaping @Sendable () -> Date = { .now }
        ) {
            self.head = head
            self.attributes = attributes
            self.progress = progress
            self.document = document
            self.farewell = farewell
            self.clock = clock
            self.date = date
        }
    }

    struct Job: Sendable {
        enum Stage: Hashable, Sendable {
            // The guest named it and has not sent its document yet.
            case announced
            case receiving
            case waiting
            case settled(PrintJobOutcome)
        }

        var id: Int32
        var name: String
        var user: String
        var options: PrintOptions
        var createdAt: Int32
        var settledAt: Int32?
        var stage = Stage.announced
        var bytes = 0
        // Cancelled in the guest while the panel was up: the panel's own answer settles it.
        var isWithdrawing = false

        var isSettled: Bool {
            if case .settled = stage { true } else { false }
        }
    }

    let timing: Timing
    private let folder: URL
    private let desk: any PrintDesk
    private let freeSpace: @Sendable () -> Int64?
    private let report: @Sendable (GuestPrintReport) -> Void
    private let log: @Sendable (String) -> Void
    private let started: Date
    private(set) var jobs: [Job] = []
    private var lastID: Int32
    private var files: [Int32: FileHandle] = [:]
    private var timeouts: [Int32: Task<Void, Never>] = [:]
    private var asking: (id: Int32, task: Task<Void, Never>)?
    private var isStopped = false

    // `folder` is this printer's alone: it is made when a document comes, and goes with the last.
    public init(
        folder: URL, desk: any PrintDesk, timing: Timing = Timing(),
        freeSpace: @escaping @Sendable () -> Int64?, report: @escaping @Sendable (GuestPrintReport) -> Void,
        log: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.folder = folder
        self.desk = desk
        self.timing = timing
        self.freeSpace = freeSpace
        self.report = report
        self.log = log
        started = timing.date()
        // Seconds since 14 November 2023, so that a machine's next worker never gives an earlier one's numbers again.
        lastID = Int32(clamping: max(0, Int(started.timeIntervalSince1970) - 1_700_000_000))
        try? FileManager.default.removeItem(at: folder)
    }

    public nonisolated func serve(_ connection: any HostStream) async {
        await PrintExchange(connection, printer: self, timing: timing).run()
    }

    public func stop() async {
        isStopped = true
        for job in jobs where !job.isSettled && job.id != asking?.id {
            settle(job.id, .withdrawn)
        }
        if let asking {
            asking.task.cancel()
            await asking.task.value
        }
        try? FileManager.default.removeItem(at: folder)
        report(.stopped)
    }

    // MARK: - Jobs

    var uptime: Int32 {
        Int32(clamping: max(0, Int(timing.date().timeIntervalSince(started))) + 1)
    }

    var openJobs: [Job] { jobs.filter { !$0.isSettled } }

    func job(_ id: Int32) -> Job? {
        jobs.first { $0.id == id }
    }

    func checkRoom() throws(IPPStatus) {
        guard !isStopped, openJobs.count < PrintLimits.waitingJobs, let free = freeSpace(),
            free > PrintLimits.freeSpace
        else { throw .busy }
    }

    func create(named name: String, by user: String, _ options: PrintOptions) throws(IPPStatus) -> Job {
        try checkRoom()
        lastID += 1
        let job = Job(id: lastID, name: Self.shown(name), user: user, options: options, createdAt: uptime)
        jobs.append(job)
        let id = job.id
        timeouts[id] = Task { [weak self, timing] in
            guard (try? await timing.clock.sleep(for: timing.document)) != nil else { return }
            await self?.giveUp(id)
        }
        return job
    }

    static func shown(_ name: String) -> String {
        let name = GuestText.capped(GuestText.escaped(name.trimmingCharacters(in: .whitespacesAndNewlines)))
        return name.isEmpty ? "Document" : name
    }

    private func giveUp(_ id: Int32) {
        guard job(id)?.stage == .announced else { return }
        settle(id, .failed("its document did not come"))
    }

    func startDocument(of id: Int32) throws(IPPStatus) {
        guard let job = job(id) else { throw .notFound }
        switch job.stage {
        case .announced: break
        case .receiving, .waiting: throw .multipleDocumentsNotSupported
        case .settled: throw .notPossible
        }
        end(timeoutOf: id)
        do {
            files[id] = try spool(id)
        } catch {
            log("Could not keep what the guest prints: \(error)")
            settle(id, .failed("the Mac could not keep it"))
            throw .internalError
        }
        set(id) { $0.stage = .receiving }
    }

    func append(_ bytes: [UInt8], to id: Int32) throws(IPPStatus) {
        guard let job = job(id), job.stage == .receiving, let file = files[id] else { throw .notPossible }
        let held = openJobs.reduce(0) { $0 + $1.bytes } + bytes.count
        guard job.bytes + bytes.count <= PrintLimits.document, held <= PrintLimits.waitingBytes,
            let free = freeSpace(), free > PrintLimits.freeSpace
        else {
            settle(id, .failed("it is too large"))
            throw .tooLarge
        }
        do {
            try file.write(contentsOf: Data(bytes))
        } catch {
            log("Could not keep what the guest prints: \(error)")
            settle(id, .failed("the Mac could not keep it"))
            throw .internalError
        }
        set(id) { $0.bytes += bytes.count }
    }

    // The document is whole. What the file is beyond its first bytes, the Mac's print system finds out.
    func endDocument(of id: Int32) throws(IPPStatus) {
        guard job(id)?.stage == .receiving, let file = files.removeValue(forKey: id) else { throw .notPossible }
        try? file.close()
        guard startsAsPDF(path(id)) else {
            settle(id, .failed("it is not a PDF"))
            throw .documentFormatError
        }
        set(id) { $0.stage = .waiting }
        askNext()
    }

    func loseDocument(of id: Int32) {
        guard job(id)?.stage == .receiving else { return }
        settle(id, .failed("it did not arrive whole"))
    }

    // The guest takes the job back.
    func withdraw(_ id: Int32) throws(IPPStatus) {
        guard let job = job(id) else { throw .notFound }
        guard !job.isSettled else { throw .notPossible }
        if let asking, asking.id == id {
            set(id) { $0.isWithdrawing = true }
            asking.task.cancel()
        } else {
            settle(id, .withdrawn)
        }
    }

    // MARK: - The person

    private func askNext() {
        guard asking == nil, !isStopped, let job = jobs.first(where: { $0.stage == .waiting }) else { return }
        let document = GuestPrintDocument(
            name: job.name, file: path(job.id), copies: job.options.copies, sides: job.options.sides,
            paper: job.options.paper, isGrey: job.options.isGrey)
        let id = job.id
        asking = (
            id,
            Task { [desk, report] in
                let outcome = await desk.ask(about: document) { report(.waits(document.name)) }
                self.answered(id, outcome)
            }
        )
    }

    private func answered(_ id: Int32, _ outcome: PrintJobOutcome) {
        asking = nil
        let isWithdrawn = isStopped || job(id)?.isWithdrawing == true
        settle(id, outcome == .cancelled && isWithdrawn ? .withdrawn : outcome)
        askNext()
    }

    private func settle(_ id: Int32, _ outcome: PrintJobOutcome) {
        guard let job = job(id), !job.isSettled else { return }
        end(timeoutOf: id)
        try? files.removeValue(forKey: id)?.close()
        try? FileManager.default.removeItem(at: path(id))
        let now = uptime
        set(id) {
            $0.stage = .settled(outcome)
            $0.settledAt = now
            $0.bytes = 0
        }
        if openJobs.isEmpty {
            try? FileManager.default.removeItem(at: folder)
        }
        let settled = jobs.filter(\.isSettled)
        if settled.count > PrintLimits.settledJobs, let oldest = settled.first {
            jobs.removeAll { $0.id == oldest.id }
        }
        report(.ended(job.name, outcome))
    }

    private func set(_ id: Int32, _ change: (inout Job) -> Void) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        change(&jobs[index])
    }

    private func end(timeoutOf id: Int32) {
        timeouts.removeValue(forKey: id)?.cancel()
    }

    // MARK: - Files

    private func path(_ id: Int32) -> URL {
        folder.appending(path: "\(id).pdf")
    }

    private func spool(_ id: Int32) throws -> FileHandle {
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let descriptor = open(path(id).path(percentEncoded: false), O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    private func startsAsPDF(_ url: URL) -> Bool {
        guard let file = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? file.close() }
        return (try? file.read(upToCount: 5)) == Data("%PDF-".utf8)
    }
}
