import CryptoKit
import Foundation
import OSMatesDomain

// Keeps the sealed copies of the questions in iCloud as DeviceAccess has them, and brings it the answers that came
// there. Every pass compares and writes what differs, so what failed is made good by a later one.
public actor CloudQuestions {
    public struct Timing: Sendable {
        // While somebody may answer. osmatesd gets no push.
        public var waiting: Duration
        // While closed questions still have to be cleaned up.
        public var cleaning: Duration
        // After a failure, doubled up to `longestRetry`.
        public var retry: Duration
        public var longestRetry: Duration
        // An account can change under a running osmatesd.
        public var accountCheck: Duration
        // Longer than a question lives. A Mac that is gone can't clean up after itself.
        public var keep: Duration

        public init(
            waiting: Duration = .seconds(3), cleaning: Duration = .seconds(60), retry: Duration = .seconds(2),
            longestRetry: Duration = .seconds(60), accountCheck: Duration = .seconds(600),
            keep: Duration = .seconds(3600)
        ) {
            self.waiting = waiting
            self.cleaning = cleaning
            self.retry = retry
            self.longestRetry = longestRetry
            self.accountCheck = accountCheck
            self.keep = keep
        }
    }

    // One record's own trouble, which holds up no other.
    private struct Retry {
        var failures = 0
        var at: Date
    }

    private let cloud: any QuestionCloud
    private let devices: DeviceAccess
    private let store: any CloudQuestionStore
    private let timing: Timing
    private let now: @Sendable () -> Date
    private let log: @Sendable (String) -> Void
    private let wakes: AsyncStream<Void>
    private let signal: AsyncStream<Void>.Continuation
    private var loaded: CloudQuestionBook?
    // The last one iCloud named. Anything else it says of the account is asked again.
    private var account: (user: String, checked: Date)?
    private var accountsSeen = 0
    // The bytes of a record iCloud may already have: a save tried again has to be the same one.
    private var sealed: [String: (readers: String, envelope: CloudEnvelope)] = [:]
    // By the record's name.
    private var retries: [String: Retry] = [:]
    // Of the last pass, until one gets through.
    private var hasFailed = false
    private var swept: Date?

    public init(
        cloud: any QuestionCloud, devices: DeviceAccess, store: any CloudQuestionStore, timing: Timing = Timing(),
        now: @escaping @Sendable () -> Date = { .now }, log: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.cloud = cloud
        self.devices = devices
        self.store = store
        self.timing = timing
        self.now = now
        self.log = log
        (wakes, signal) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    public nonisolated func wake() { signal.yield() }

    // For osmatesd's whole life.
    public func run() async {
        devices.whenCloudCopiesChange { [signal] in signal.yield() }
        let changes = cloud.accountChanges()
        let following = Task { for await _ in changes { accountChanged() } }
        defer { following.cancel() }
        wake()
        var failures = 0
        var timer: Task<Void, Never>?
        defer { timer?.cancel() }
        for await _ in wakes {
            timer?.cancel()
            var wait: Duration?
            do {
                wait = try await pass()
                failures = 0
            } catch {
                log("Questions in iCloud: \(error)")
                wait = backoff(failures)
                switch error as? CloudFailure {
                case .unreachable(let asked?): wait = max(backoff(failures), asked)
                // The device that is told to turn notifications on again says so, and that wakes.
                case .dataDeleted: wait = nil
                default: break
                }
                failures += 1
            }
            if let wait {
                timer = Task { [signal] in
                    try? await Task.sleep(for: wait)
                    if !Task.isCancelled { signal.yield() }
                }
            }
        }
    }

    private func accountChanged() {
        account = nil
        accountsSeen += 1
        wake()
    }

    private func backoff(_ failures: Int) -> Duration {
        min(timing.longestRetry, timing.retry * (1 << min(failures, 16)))
    }

    // How long until the next one has something to do. Nil waits for a change. Throws when nothing gets through.
    func pass() async throws -> Duration? {
        do {
            return try await exchange()
        } catch {
            account = nil
            hasFailed = true
            let failure = error as? CloudFailure ?? .unreachable()
            await devices.cloudFailed(failure)
            if failure == .dataDeleted { try forgetWritten() }
            throw error
        }
    }

    // Answers come first, so that nothing that can't be written holds one up.
    private func exchange() async throws -> Duration? {
        var book = try book()
        guard try await isSignedIn(&book) else { return nil }
        var isRead = true
        // After a failure a read says whether iCloud is there again.
        if !book.written.isEmpty || hasFailed { isRead = try await collect(&book) }
        let open = book.written.filter { !$0.value.isClosed }.map(\.key).sorted()
        let copies = try await devices.cloudCopies(closing: open)
        retries = retries.filter { name, _ in copies.contains { $0.name == name } }
        var hasPublished = false
        for copy in copies { hasPublished = try await tryWriting(copy, &book) || hasPublished }
        try await clean(&book, sweeps: hasPublished)
        hasFailed = !isRead || !retries.isEmpty
        await devices.cloudFailed(hasFailed ? .unreachable() : nil)

        var waits = retries.values.map { Duration.seconds(max(0, $0.at.timeIntervalSince(now()))) }
        if !book.written.isEmpty { waits.append(timing.cleaning) }
        if book.written.contains(where: { !$0.value.isClosed }) { waits.append(timing.waiting) }
        if hasFailed { waits.append(timing.longestRetry) }
        return waits.min()
    }

    private func book() throws -> CloudQuestionBook {
        if let loaded { return loaded }
        let book = try store.load()
        loaded = book
        return book
    }

    private func keep(_ book: CloudQuestionBook) throws {
        guard book != loaded else { return }
        try store.save(book)
        loaded = book
    }

    // What waits is written anew once the person wants it there again.
    private func forgetWritten() throws {
        sealed = [:]
        retries = [:]
        try keep(CloudQuestionBook(account: try book().account))
    }

    private func isSignedIn(_ book: inout CloudQuestionBook) async throws -> Bool {
        let at = now()
        let user: String
        if let account, at.timeIntervalSince(account.checked) < TimeInterval(timing.accountCheck.components.seconds) {
            user = account.user
        } else {
            let seen = accountsSeen
            let found = try await cloud.account()
            await devices.cloudAccount(is: found)
            switch found {
            case .signedIn(let name): user = name
            case .signedOut:
                account = nil
                return false
            case .unavailable: throw CloudFailure.unreachable()
            }
            // One that changed meanwhile is asked again.
            if seen == accountsSeen { account = (user, at) }
        }
        if book.account != user {
            // What it wrote for another account stays there, out of reach.
            book = CloudQuestionBook(account: user)
            sealed = [:]
            retries = [:]
            try keep(book)
        }
        return true
    }

    // MARK: - Writing

    // Whether a question was new. Throws only what stops every record.
    private func tryWriting(_ copy: CloudCopy, _ book: inout CloudQuestionBook) async throws -> Bool {
        let failures = retries[copy.name]?.failures ?? 0
        if let retry = retries[copy.name], now() < retry.at { return false }
        var isNew = false
        if try await attempt({ isNew = try await write(copy, &book) }) {
            retries[copy.name] = nil
        } else {
            let wait = backoff(failures) / .seconds(1)
            retries[copy.name] = Retry(failures: failures + 1, at: now() + wait)
        }
        return isNew
    }

    // Whether a question was new.
    private func write(_ copy: CloudCopy, _ book: inout CloudQuestionBook) async throws -> Bool {
        let readers = Self.fingerprint(of: copy)
        let isClosing = copy.kind == .closing
        guard var written = book.written[copy.question] else {
            // One that ended before iCloud had it, or that no device reads there.
            guard !isClosing, !copy.readers.isEmpty else { return false }
            let until = now() + 2 * RemoteQuestion.lifetime
            book.written[copy.question] = .init(readers: nil, isClosed: false, until: until)
            try keep(book)
            try await publish(copy, readers)
            book.written[copy.question]?.readers = readers
            try keep(book)
            return true
        }
        guard isClosing != written.isClosed || written.readers != readers else { return false }
        if copy.readers.isEmpty {
            // A device that was removed as the question closed has a copy of either.
            try await cloud.remove([
                CloudRecordName.question(copy.question), CloudRecordName.closing(of: copy.question),
            ])
        } else if isClosing == written.isClosed, written.readers != nil {
            try await cloud.replace(try record(copy, readers))
        } else {
            try await publish(copy, readers)
        }
        written.isClosed = isClosing
        written.readers = readers
        book.written[copy.question] = written
        try keep(book)
        return false
    }

    // This Mac's names can be foreseen, so a stranger's record goes, and the new one makes the notification. Whoever
    // takes the name again at once gets it written over, which costs the notification alone.
    private func publish(_ copy: CloudCopy, _ readers: String) async throws {
        let record = try record(copy, readers)
        if try await isThere(record) { return }
        try await cloud.remove([record.name])
        if try await !isThere(record) { try await cloud.replace(record) }
    }

    private func isThere(_ record: CloudRecord) async throws -> Bool {
        switch try await cloud.create(record) {
        case .created: true
        case .taken: try await cloud.record(named: record.name) == record
        }
    }

    private func record(_ copy: CloudCopy, _ readers: String) throws -> CloudRecord {
        let envelope: CloudEnvelope
        if let kept = sealed[copy.name], kept.readers == readers {
            envelope = kept.envelope
        } else {
            envelope = try copy.sealed()
            sealed[copy.name] = (readers, envelope)
        }
        return CloudRecord(kind: copy.kind, name: copy.name, envelope: envelope)
    }

    private static func fingerprint(of copy: CloudCopy) -> String {
        QuestionToken.digest(of: copy.readers.map { "\($0.key.thumbprint) \($0.token)" }.joined(separator: "\n"))
    }

    // MARK: - Reading

    // DeviceAccess decides what counts. False when iCloud couldn't be read. An answer that couldn't be decided on is
    // read again, since the cursor stays, and holds up no other.
    private func collect(_ book: inout CloudQuestionBook) async throws -> Bool {
        var changes = CloudChanges(records: [], cursor: book.cursor)
        let cursor = book.cursor
        guard try await attempt({ changes = try await cloud.changes(since: cursor) }) else { return false }
        var (read, isDecided) = ([String](), true)
        for record in changes.records where record.kind == .answer {
            // A device's answer is one token.
            guard record.envelope.tokens.count == 1 else { continue }
            do {
                if try await devices.answerFromCloud(record.envelope.tokens[0]) { read.append(record.name) }
            } catch {
                log("An answer from iCloud: \(error)")
                isDecided = false
            }
        }
        if !read.isEmpty { _ = try await attempt { try await cloud.remove(read) } }
        if isDecided {
            book.cursor = changes.cursor
            try keep(book)
        }
        return true
    }

    private func clean(_ book: inout CloudQuestionBook, sweeps: Bool) async throws {
        let now = now()
        let over = book.written.filter { $0.value.isClosed && now >= $0.value.until }.map(\.key)
        let names = over.flatMap { [CloudRecordName.question($0), CloudRecordName.closing(of: $0)] }
        if !names.isEmpty, try await attempt({ try await cloud.remove(names) }) {
            for id in over { book.written[id] = nil }
            for name in names { sealed[name] = nil }
            try keep(book)
        }
        let keep = TimeInterval(timing.keep.components.seconds)
        guard sweeps, swept.map({ now.timeIntervalSince($0) >= keep }) ?? true else { return }
        let isSwept = try await attempt {
            let old = try await cloud.names(before: now - keep)
            if !old.isEmpty { try await cloud.remove(old) }
        }
        if isSwept { swept = now }
    }

    // False after a failure that isn't iCloud's as a whole.
    private func attempt(_ body: () async throws -> Void) async throws -> Bool {
        do {
            try await body()
            return true
        } catch let failure as CloudFailure {
            throw failure
        } catch {
            log("Questions in iCloud: \(error)")
            return false
        }
    }
}
