import CloudKit
import Foundation
import OSMatesRemoteProtocol

// The words iCloud's notifications have before the extension opened the question, as keys of the app's strings.
public struct CloudAlerts: Hashable, Sendable {
    public var question: String
    public var closing: String

    public init(question: String, closing: String) {
        self.question = question
        self.closing = closing
    }
}

public struct CloudKitRecords: QuestionRecords {
    private let container: CKContainer
    private let alerts: CloudAlerts?
    private var database: CKDatabase { container.privateCloudDatabase }

    // Only with the container of this build's entitlements: CloudKit ends an app that asks for another. The extension
    // has no alerts, since only the app subscribes.
    public init(container: String, alerts: CloudAlerts?) {
        self.container = CKContainer(identifier: container)
        self.alerts = alerts
    }

    private static let configuration: CKOperation.Configuration = {
        let configuration = CKOperation.Configuration()
        configuration.qualityOfService = .userInitiated
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 20
        return configuration
    }()

    public func userName() async throws -> String {
        try await container.configuredWith(configuration: Self.configuration) { container in
            switch try await container.accountStatus() {
            case .noAccount: throw CloudFailure.noAccount
            case .restricted: throw CloudFailure.restricted
            default: return try await container.userRecordID().recordName
            }
        }
    }

    public func create(_ record: QuestionRecord) async throws -> Bool {
        let record = try CloudSchema.record(record)
        do {
            try await save(record)
        } catch {
            switch CloudRecovery(from: error, saving: record.recordID) {
            case .nameTaken: return false
            case .makeZone: break
            case .replaceZone:
                try await database.configuredWith(configuration: Self.configuration) { database in
                    _ = try await database.deleteRecordZone(withID: CloudSchema.zone)
                }
            case nil: throw error
            }
            try await makeZone()
            do {
                try await save(record)
            } catch {
                guard CloudRecovery(from: error, saving: record.recordID) == .nameTaken else { throw error }
                return false
            }
        }
        return true
    }

    private func save(_ record: CKRecord) async throws {
        try await database.configuredWith(configuration: Self.configuration) { database in
            let results = try await database.modifyRecords(
                saving: [record], deleting: [], savePolicy: .ifServerRecordUnchanged, atomically: true)
            for result in results.saveResults.values { _ = try result.get() }
        }
    }

    private func makeZone() async throws {
        try await database.configuredWith(configuration: Self.configuration) { database in
            _ = try await database.save(CKRecordZone(zoneID: CloudSchema.zone))
        }
    }

    public func record(named name: String) async throws -> QuestionRecord? {
        try await database.configuredWith(configuration: Self.configuration) { database in
            do {
                return CloudSchema.read(try await database.record(for: CloudSchema.id(name)))
            } catch let error as CKError where [.unknownItem, .zoneNotFound].contains(error.code) {
                return nil
            }
        }
    }

    // The Mac deletes what is older than an hour, so the zone is small.
    public func all() async throws -> [QuestionRecord] {
        try await database.configuredWith(configuration: Self.configuration) { database in
            var (token, records, more) = (CKServerChangeToken?.none, [QuestionRecord](), true)
            while more {
                do {
                    let changes = try await database.recordZoneChanges(
                        inZoneWith: CloudSchema.zone, since: token, desiredKeys: [CloudSchema.sealed])
                    records += changes.modificationResultsByID.values.compactMap {
                        (try? $0.get().record).flatMap(CloudSchema.read)
                    }
                    (token, more) = (changes.changeToken, changes.moreComing)
                } catch let error as CKError where error.code == .zoneNotFound {
                    return []
                }
            }
            return records
        }
    }

    // Each result is read by itself: Production refuses a subscription whose form wasn't deployed, while the operation
    // as a whole succeeds.
    public func subscribe() async throws {
        guard let alerts else { return }
        try await makeZone()
        try await database.configuredWith(configuration: Self.configuration) { database in
            let results = try await database.modifySubscriptions(
                saving: CloudSchema.subscriptions(alerts), deleting: [])
            for result in results.saveResults.values { _ = try result.get() }
        }
    }

    public func unsubscribe() async throws {
        // With the zone its subscriptions are gone too.
        let gone: [CKError.Code] = [.unknownItem, .zoneNotFound, .userDeletedZone]
        try await database.configuredWith(configuration: Self.configuration) { database in
            let results = try await database.modifySubscriptions(saving: [], deleting: CloudSchema.subscriptionIDs)
            for result in results.deleteResults.values {
                do { try result.get() } catch let error as CKError where gone.contains(error.code) {}
            }
        }
    }
}

enum CloudSchema {
    static let zone = CKRecordZone.ID(zoneName: "Questions")
    static let sealed = "sealed"

    static func id(_ name: String) -> CKRecord.ID { CKRecord.ID(recordName: name, zoneID: zone) }

    static func record(_ record: QuestionRecord) throws -> CKRecord {
        let made = CKRecord(recordType: record.kind.rawValue, recordID: id(record.name))
        made.encryptedValues[sealed] = try record.envelope.data()
        return made
    }

    // Nil for a record this version can't read. Anybody with the account can put one there.
    static func read(_ record: CKRecord) -> QuestionRecord? {
        guard let kind = QuestionRecord.Kind(rawValue: record.recordType),
            let data = record.encryptedValues[sealed] as? Data, let envelope = try? SealedEnvelope(data: data)
        else { return nil }
        return QuestionRecord(kind: kind, name: record.recordID.recordName, envelope: envelope)
    }

    static let subscriptionIDs = [QuestionRecord.Kind.question, .closing].map(subscriptionID)

    static func subscriptions(_ alerts: CloudAlerts) -> [CKQuerySubscription] {
        [
            subscription(.question, alert: alerts.question, sound: "default"),
            subscription(.closing, alert: alerts.closing, sound: nil),
        ]
    }

    private static func subscriptionID(_ kind: QuestionRecord.Kind) -> String { "\(kind.rawValue.lowercased())-1" }

    private static func subscription(
        _ kind: QuestionRecord.Kind, alert: String, sound: String?
    ) -> CKQuerySubscription {
        let subscription = CKQuerySubscription(
            recordType: kind.rawValue, predicate: NSPredicate(value: true), subscriptionID: subscriptionID(kind),
            options: .firesOnRecordCreation)
        subscription.zoneID = zone
        let info = CKSubscription.NotificationInfo()
        info.alertLocalizationKey = alert
        info.soundName = sound
        info.shouldSendMutableContent = true
        // Without buttons: when the extension fails, the alert offers no answer to words nobody checked.
        info.category = QuestionCategory.unread.rawValue
        subscription.notificationInfo = info
        return subscription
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
        // The same code with this key: the account's encryption keys were reset, and the old zone has to go first.
        case .zoneNotFound where error.userInfo[CKErrorUserDidResetEncryptedDataKey] != nil: self = .replaceZone
        case .zoneNotFound: self = .makeZone
        // `.userDeletedZone` isn't undone: the person removed the app's data in the system's settings.
        default: return nil
        }
    }
}
