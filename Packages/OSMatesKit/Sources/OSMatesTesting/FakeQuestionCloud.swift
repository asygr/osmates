import Foundation
import OSMatesApplication
import OSMatesDomain
import Synchronization

// The person's private database in memory, with a stranger's hand in it where a test wants one.
public final class FakeQuestionCloud: QuestionCloud {
    public struct Entry: Hashable, Sendable {
        public var record: CloudRecord
        public var madeAt: Date
        var change: Int
    }

    private struct State {
        var account: CloudAccount
        var entries: [String: Entry] = [:]
        var change = 0
        var failures: [any Error & Sendable] = []
        var losesReply = false
        // Every write of these throws, as one iCloud refuses.
        var refused: Set<String> = []
        // Taken again by somebody else as soon as they are free.
        var contested: Set<String> = []
        var isDeleted = false
        var watchers: [AsyncStream<Void>.Continuation] = []
        // As devices were told: a replacement brings none.
        var created: [String] = []
    }

    private let state: Mutex<State>
    private let now: @Sendable () -> Date

    public init(account: CloudAccount = .signedIn("account"), now: @escaping @Sendable () -> Date = { .now }) {
        state = Mutex(State(account: account))
        self.now = now
    }

    public var records: [String: CloudRecord] { state.withLock { $0.entries.mapValues(\.record) } }
    public var created: [String] { state.withLock { $0.created } }
    public var isFollowed: Bool { state.withLock { !$0.watchers.isEmpty } }

    public func signIn(as account: CloudAccount) {
        let watchers = state.withLock { state in
            state.account = account
            return state.watchers
        }
        for watcher in watchers { watcher.yield() }
    }

    // Without a word to those who follow it.
    public func becomes(_ account: CloudAccount) { state.withLock { $0.account = account } }

    public func refuse(_ names: Set<String>) { state.withLock { $0.refused = names } }
    public func contest(_ names: Set<String>) { state.withLock { $0.contested = names } }

    // As the person deletes the app's data in the system's settings, and a device makes the zone again.
    public func deleteData() {
        state.withLock {
            $0.entries = [:]
            $0.isDeleted = true
        }
    }
    public func makeZone() { state.withLock { $0.isDeleted = false } }

    // The next call throws `error`.
    public func fail(with error: any Error & Sendable) { state.withLock { $0.failures.append(error) } }

    // The next record is made and its answer is lost.
    public func loseNextReply() { state.withLock { $0.losesReply = true } }

    // As a device, or anyone else with the account, writes and deletes.
    public func put(_ record: CloudRecord) { state.withLock { put(record, in: &$0) } }
    public func take(_ name: String) { state.withLock { $0.entries[name] = nil } }

    private func put(_ record: CloudRecord, in state: inout State) {
        state.change += 1
        let madeAt = state.entries[record.name]?.madeAt ?? now()
        state.entries[record.name] = Entry(record: record, madeAt: madeAt, change: state.change)
    }

    private func call<Value>(_ body: (inout State) throws -> Value) throws -> Value {
        try state.withLock { state in
            if !state.failures.isEmpty { throw state.failures.removeFirst() }
            if state.isDeleted { throw CloudFailure.dataDeleted }
            return try body(&state)
        }
    }

    public func account() async throws -> CloudAccount { state.withLock { $0.account } }

    public func accountChanges() -> AsyncStream<Void> {
        let (changes, watcher) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        state.withLock { $0.watchers.append(watcher) }
        return changes
    }

    public func create(_ record: CloudRecord) async throws -> CloudCreation {
        try call { state in
            guard !state.refused.contains(record.name) else { throw URLError(.cannotCreateFile) }
            if state.contested.contains(record.name) {
                put(CloudRecord(kind: record.kind, name: record.name, envelope: CloudEnvelope(tokens: [])), in: &state)
            }
            guard state.entries[record.name] == nil else { return .taken }
            put(record, in: &state)
            state.created.append(record.name)
            guard !state.losesReply else {
                state.losesReply = false
                throw URLError(.networkConnectionLost)
            }
            return .created
        }
    }

    public func replace(_ record: CloudRecord) async throws {
        try call { state in
            guard !state.refused.contains(record.name) else { throw URLError(.cannotCreateFile) }
            put(record, in: &state)
        }
    }

    public func record(named name: String) async throws -> CloudRecord? { try call { $0.entries[name]?.record } }

    public func changes(since cursor: Data?) async throws -> CloudChanges {
        try call { state in
            let start = cursor.flatMap { Int(String(decoding: $0, as: UTF8.self)) } ?? 0
            let records = state.entries.values.filter { $0.change > start }.sorted { $0.change < $1.change }
            return CloudChanges(records: records.map(\.record), cursor: Data(String(state.change).utf8))
        }
    }

    public func remove(_ names: [String]) async throws {
        try call { state in for name in names { state.entries[name] = nil } }
    }

    public func names(before date: Date) async throws -> [String] {
        try call { $0.entries.filter { $0.value.madeAt < date }.map(\.key) }
    }
}

public final class FakeCloudQuestionStore: CloudQuestionStore {
    private let state = Mutex(CloudQuestionBook())

    public init() {}

    public var book: CloudQuestionBook { state.withLock { $0 } }

    public func load() throws -> CloudQuestionBook { book }
    public func save(_ book: CloudQuestionBook) throws { state.withLock { $0 = book } }
}
