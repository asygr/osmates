import Foundation
import OSMatesDomain

public struct CloudRecord: Hashable, Sendable {
    public var kind: CloudRecordKind
    public var name: String
    public var envelope: CloudEnvelope

    public init(kind: CloudRecordKind, name: String, envelope: CloudEnvelope) {
        self.kind = kind
        self.name = name
        self.envelope = envelope
    }
}

public enum CloudCreation: Hashable, Sendable {
    case created
    // Something has the name: this Mac's own record after a lost reply, or somebody else's.
    case taken
}

public struct CloudChanges: Sendable {
    // The oldest first. Records of a kind or a form this version can't read aren't here.
    public var records: [CloudRecord]
    // Where to go on. Opaque. The one before stays when a record couldn't be read, so that it comes again.
    public var cursor: Data?

    public init(records: [CloudRecord], cursor: Data?) {
        self.records = records
        self.cursor = cursor
    }
}

// iCloud as a whole, where any other error is one record's.
public enum CloudFailure: Error, Hashable, Sendable {
    // With the time it asks to be left alone.
    case unreachable(wait: Duration? = nil)
    // The person deleted the app's data in the system's settings, which only they undo.
    case dataDeleted
}

// The one zone of the person's own private database. Whoever has the Apple Account can write, copy and delete in it.
public protocol QuestionCloud: Sendable {
    func account() async throws -> CloudAccount
    // Ends with whoever reads it.
    func accountChanges() -> AsyncStream<Void>
    // Never changes a record that is there.
    func create(_ record: CloudRecord) async throws -> CloudCreation
    // Writes over what is there. Devices get no notification for it.
    func replace(_ record: CloudRecord) async throws
    // Nil when there is none, or none this version can read.
    func record(named name: String) async throws -> CloudRecord?
    // Everything written since the cursor, or all of it for nil and for a cursor iCloud no longer knows.
    func changes(since cursor: Data?) async throws -> CloudChanges
    // A name that isn't there is no failure.
    func remove(_ names: [String]) async throws
    // The names of the records made before `date`, whichever Mac or device made them.
    func names(before date: Date) async throws -> [String]
}

// What this Mac wrote to iCloud, so that an osmatesd that starts again can end it.
public struct CloudQuestionBook: Codable, Hashable, Sendable {
    public struct Written: Codable, Hashable, Sendable {
        // Of the tokens in the record, not of the sealed bytes. Nil until iCloud has it.
        public var readers: String?
        public var isClosed: Bool
        // Every device has read it by then, or doesn't need it any more.
        public var until: Date

        public init(readers: String?, isClosed: Bool, until: Date) {
            self.readers = readers
            self.isClosed = isClosed
            self.until = until
        }
    }

    public var account: String?
    public var cursor: Data?
    public var written: [String: Written]

    public init(account: String? = nil, cursor: Data? = nil, written: [String: Written] = [:]) {
        self.account = account
        self.cursor = cursor
        self.written = written
    }
}

public protocol CloudQuestionStore: Sendable {
    // Empty when nothing was stored yet.
    func load() throws -> CloudQuestionBook
    func save(_ book: CloudQuestionBook) throws
}
