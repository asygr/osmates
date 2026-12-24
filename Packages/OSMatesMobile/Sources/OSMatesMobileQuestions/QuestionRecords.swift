import Foundation
import OSMatesRemoteProtocol

public struct QuestionRecord: Hashable, Sendable {
    public enum Kind: String, Sendable, CaseIterable {
        case question = "Question"
        case closing = "Closing"
        case answer = "Answer"
    }

    public var kind: Kind
    public var name: String
    public var envelope: SealedEnvelope

    public init(kind: Kind, name: String, envelope: SealedEnvelope) {
        self.kind = kind
        self.name = name
        self.envelope = envelope
    }
}

// The one zone of the person's own private database. Whoever has the Apple Account can write, copy and delete in it, so
// nothing in it counts until its signature is right.
public protocol QuestionRecords: Sendable {
    // The name CloudKit gives the account in this container.
    func userName() async throws -> String
    // False when something has the name already. It never changes a record that is there.
    func create(_ record: QuestionRecord) async throws -> Bool
    // Nil when there is none, or none this version can read.
    func record(named name: String) async throws -> QuestionRecord?
    // Everything in the zone this version can read.
    func all() async throws -> [QuestionRecord]
    func subscribe() async throws
    func unsubscribe() async throws
}

public enum CloudFailure: Error, Hashable, Sendable {
    case noAccount
    case restricted
    // Another record has the answer's name.
    case nameTaken
    case notInThisBuild
}
