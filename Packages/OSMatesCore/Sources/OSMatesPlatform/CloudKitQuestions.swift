import CloudKit
import CryptoKit
import Foundation
import OSMatesApplication
import OSMatesDomain
import Security

// The port over CloudKit's private database.
public struct CloudKitQuestions: QuestionCloud {
    public static let container = "iCloud.com.osmates.OSMates"
    // One request takes no more.
    private static let largestBatch = 400

    private let ckContainer: CKContainer
    private var database: CKDatabase { ckContainer.privateCloudDatabase }

    private init(_ container: CKContainer) { ckContainer = container }

    // Nil without the container in this program's signature: CloudKit ends a process that asks for one it doesn't have.
    public static func entitled() -> CloudKitQuestions? {
        guard let task = SecTaskCreateFromSelf(nil),
            let containers = SecTaskCopyValueForEntitlement(
                task, "com.apple.developer.icloud-container-identifiers" as CFString, nil) as? [String],
            containers.contains(container)
        else { return nil }
        return CloudKitQuestions(CKContainer(identifier: container))
    }

    private var configuration: CKOperation.Configuration {
        let configuration = CKOperation.Configuration()
        configuration.qualityOfService = .userInitiated
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 20
        return configuration
    }

    // MARK: - The port

    public func account() async throws -> CloudAccount {
        try await patiently {
            switch try await ckContainer.accountStatus() {
            case .available:
                let user = try await ckContainer.userRecordID().recordName
                return .signedIn(Base64URL.encode(Data(SHA256.hash(data: Data(user.utf8)))))
            case .noAccount: return .signedOut
            default: return .unavailable
            }
        }
    }

    public func accountChanges() -> AsyncStream<Void> { AccountChanges.stream() }

    public func create(_ record: CloudRecord) async throws -> CloudCreation {
        try await write(record, policy: .ifServerRecordUnchanged) ? .created : .taken
    }

    public func replace(_ record: CloudRecord) async throws { _ = try await write(record, policy: .allKeys) }

    public func record(named name: String) async throws -> CloudRecord? {
        try await configured { database in
            do {
                return CloudSchema.read(try await database.record(for: CloudSchema.id(name)))
            } catch let error as CKError where [.unknownItem, .zoneNotFound].contains(error.code) {
                return nil
            }
        }
    }

    public func remove(_ names: [String]) async throws {
        for start in stride(from: 0, to: names.count, by: Self.largestBatch) {
            let ids = names[start..<min(start + Self.largestBatch, names.count)].map(CloudSchema.id)
            try await configured { database in
                do {
                    let results = try await database.modifyRecords(saving: [], deleting: ids, atomically: false)
                    for result in results.deleteResults.values {
                        do { try result.get() } catch let error as CKError where error.code == .unknownItem {}
                    }
                } catch let error as CKError where error.code == .zoneNotFound {}
            }
        }
    }

    public func changes(since cursor: Data?) async throws -> CloudChanges {
        let (records, token, isWhole) = try await zoneChanges(
            since: cursor.flatMap(Self.token), desiredKeys: [CloudSchema.sealed])
        return CloudChanges(
            records: records.compactMap(CloudSchema.read), cursor: isWhole ? try token.map(Self.cursor) : cursor)
    }

    public func names(before date: Date) async throws -> [String] {
        try await zoneChanges(since: nil, desiredKeys: []).records
            .filter { $0.creationDate.map { $0 < date } ?? false }.map(\.recordID.recordName)
    }

    // MARK: -

    // False when another record has the name.
    private func write(
        _ record: CloudRecord, policy: CKModifyRecordsOperation.RecordSavePolicy
    ) async throws -> Bool {
        let record = try CloudSchema.record(record)
        do {
            try await save(record, policy)
        } catch {
            switch CloudRecovery(from: error, saving: record.recordID) {
            case .nameTaken: return false
            case .makeZone: break
            case .replaceZone:
                try await configured { _ = try await $0.deleteRecordZone(withID: CloudSchema.zone) }
            case nil: throw error
            }
            try await configured { _ = try await $0.save(CKRecordZone(zoneID: CloudSchema.zone)) }
            do {
                try await save(record, policy)
            } catch {
                guard CloudRecovery(from: error, saving: record.recordID) == .nameTaken else { throw error }
                return false
            }
        }
        return true
    }

    private func save(_ record: CKRecord, _ policy: CKModifyRecordsOperation.RecordSavePolicy) async throws {
        try await configured { database in
            let results = try await database.modifyRecords(
                saving: [record], deleting: [], savePolicy: policy, atomically: true)
            for result in results.saveResults.values { _ = try result.get() }
        }
    }

    // The oldest first, since the first answer counts. Not whole when a record couldn't be read.
    private func zoneChanges(
        since start: CKServerChangeToken?, desiredKeys: [CKRecord.FieldKey]
    ) async throws -> (records: [CKRecord], token: CKServerChangeToken?, isWhole: Bool) {
        try await configured { database in
            var (token, records, isWhole, more) = (start, [CKRecord](), true, true)
            while more {
                do {
                    let changes = try await database.recordZoneChanges(
                        inZoneWith: CloudSchema.zone, since: token, desiredKeys: desiredKeys)
                    let read = CloudSchema.loaded(
                        changes.modificationResultsByID.values.map { $0.map(\.record) })
                    records += read.records
                    isWhole = isWhole && read.isWhole
                    (token, more) = (changes.changeToken, changes.moreComing)
                } catch let error as CKError where error.code == .changeTokenExpired && token != nil {
                    (token, records, isWhole) = (nil, [], true)
                } catch let error as CKError where error.code == .zoneNotFound {
                    return ([], nil, true)
                }
            }
            return (
                records.sorted { ($0.modificationDate ?? .distantPast) < ($1.modificationDate ?? .distantPast) }, token,
                isWhole
            )
        }
    }

    private func configured<Value: Sendable>(
        _ body: @Sendable (CKDatabase) async throws -> Value
    ) async throws -> Value {
        try await patiently { try await database.configuredWith(configuration: configuration, body: body) }
    }

    private func patiently<Value: Sendable>(_ body: () async throws -> Value) async throws -> Value {
        do { return try await body() } catch let error as CKError {
            throw CloudFailure(error) ?? error
        }
    }

    private static func token(_ cursor: Data) -> CKServerChangeToken? {
        try? NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: cursor)
    }

    private static func cursor(_ token: CKServerChangeToken) throws -> Data {
        try NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: true)
    }
}

enum CloudSchema {
    static let zone = CKRecordZone.ID(zoneName: "Questions")
    static let sealed = "sealed"

    static func id(_ name: String) -> CKRecord.ID { CKRecord.ID(recordName: name, zoneID: zone) }

    static func record(_ record: CloudRecord) throws -> CKRecord {
        let made = CKRecord(recordType: record.kind.rawValue, recordID: id(record.name))
        made.encryptedValues[sealed] = try record.envelope.data()
        return made
    }

    // A record that is gone by now is no failure.
    static func loaded(_ results: [Result<CKRecord, any Error>]) -> (records: [CKRecord], isWhole: Bool) {
        var (records, isWhole) = ([CKRecord](), true)
        for result in results {
            do { records.append(try result.get()) } catch let error as CKError where error.code == .unknownItem {} catch
            { isWhole = false }
        }
        return (records, isWhole)
    }

    // Nil for a record this version can't read. Anybody with the account can put one there.
    static func read(_ record: CKRecord) -> CloudRecord? {
        guard let kind = CloudRecordKind(rawValue: record.recordType),
            let data = record.encryptedValues[sealed] as? Data, let envelope = try? CloudEnvelope(data: data)
        else { return nil }
        return CloudRecord(kind: kind, name: record.recordID.recordName, envelope: envelope)
    }
}

// What a failed save asks for.
enum CloudRecovery: Equatable {
    case nameTaken, makeZone, replaceZone

    init?(from error: any Error, saving id: CKRecord.ID) {
        guard var error = error as? CKError else { return nil }
        if error.code == .partialFailure, let inner = error.partialErrorsByItemID?[id] as? CKError { error = inner }
        switch error.code {
        case .serverRecordChanged: self = .nameTaken
        // The same code with this key means the account's encryption keys were reset, and the old zone must go first.
        case .zoneNotFound where error.userInfo[CKErrorUserDidResetEncryptedDataKey] != nil: self = .replaceZone
        case .zoneNotFound: self = .makeZone
        // `.userDeletedZone` isn't undone here: the person removed the app's iCloud data in Settings.
        default: return nil
        }
    }
}

extension CloudFailure {
    // Nil for the trouble of one record.
    init?(_ error: CKError) {
        let inner =
            error.code == .partialFailure ? error.partialErrorsByItemID?.values.compactMap { $0 as? CKError } : nil
        for error in [error] + (inner ?? []) {
            if let wait = error.retryAfterSeconds {
                self = .unreachable(wait: .seconds(wait))
                return
            }
            switch error.code {
            case .networkUnavailable, .networkFailure, .serviceUnavailable, .requestRateLimited, .zoneBusy,
                .notAuthenticated, .accountTemporarilyUnavailable:
                self = .unreachable()
                return
            case .userDeletedZone:
                self = .dataDeleted
                return
            default: continue
            }
        }
        return nil
    }
}

// CloudKit posts on any queue.
final class AccountChanges: @unchecked Sendable {
    private let observer: any NSObjectProtocol

    private init(_ changed: @escaping @Sendable () -> Void) {
        observer = NotificationCenter.default.addObserver(forName: .CKAccountChanged, object: nil, queue: nil) { _ in
            changed()
        }
    }

    static func stream() -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let changes = AccountChanges { continuation.yield() }
            continuation.onTermination = { _ in changes.end() }
        }
    }

    private func end() { NotificationCenter.default.removeObserver(observer) }
}
