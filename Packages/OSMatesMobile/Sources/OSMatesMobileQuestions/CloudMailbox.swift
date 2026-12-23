import CryptoKit
import Foundation
import OSMatesMobileApplication
import OSMatesMobileDevice
import OSMatesMobileDomain
import OSMatesRemoteProtocol

// Questions and answers over the records of iCloud.
public struct CloudMailbox: QuestionCloud {
    // Nil in a build without iCloud.
    private let records: (any QuestionRecords)?
    private let keys: any DeviceKeys

    public init(records: (any QuestionRecords)?, keys: any DeviceKeys) {
        self.records = records
        self.keys = keys
    }

    private func zone() throws(CloudFailure) -> any QuestionRecords {
        guard let records else { throw .notInThisBuild }
        return records
    }

    public func state() async -> CloudState {
        do {
            let name = try await zone().userName()
            return .ready(account: Data(SHA256.hash(data: Data(name.utf8))).base64URL)
        } catch CloudFailure.notInThisBuild {
            return .notInThisBuild
        } catch CloudFailure.noAccount {
            return .noAccount
        } catch CloudFailure.restricted {
            return .restricted
        } catch {
            return .unavailable
        }
    }

    public func subscribe() async throws { try await zone().subscribe() }
    public func unsubscribe() async throws { try await zone().unsubscribe() }

    public func questions(of macs: [PairedMac]) async throws -> [AgentQuestion] {
        let records = try await zone().all()
        let key = try await keys.sealingKey()
        let reader = QuestionReader(macs)
        var closings: [String: OpenedClosing] = [:]
        for record in records where record.kind == .closing {
            // One that can't be opened is another device's, or nobody's.
            guard let opened = try? reader.closing(in: record.envelope, named: record.name, with: key) else { continue }
            closings[opened.questionID] = opened
        }
        return records.filter { $0.kind == .question }.compactMap { record in
            guard let opened = try? reader.question(in: record.envelope, named: record.name, with: key) else {
                return nil
            }
            let closing = closings[opened.question.id].flatMap { $0.macID == opened.macID ? $0.closing : nil }
            return AgentQuestion(opened, closing: closing)
        }
    }

    public func send(_ answer: SentAnswer) async throws {
        let zone = try zone()
        let record = QuestionRecord(
            kind: .answer, name: QuestionRecordName.answer(answer.id, to: answer.question.questionID),
            envelope: SealedEnvelope(tokens: [answer.sealed]))
        guard try await !zone.create(record) else { return }
        // Its own from a try whose reply got lost, or somebody else's.
        guard try await zone.record(named: record.name) == record else { throw CloudFailure.nameTaken }
    }
}
