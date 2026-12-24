import CloudKit
import OSMatesApplication
import OSMatesDomain
import Testing

@testable import OSMatesPlatform

// Records as CloudKit has them, made and read without a call to iCloud.
@Suite struct CloudKitQuestionsTests {
    @Test(arguments: CloudRecordKind.allCases) func aRecordComesBackAsItWent(_ kind: CloudRecordKind) throws {
        let record = CloudRecord(kind: kind, name: "apr-1", envelope: CloudEnvelope(tokens: ["a.b..c."]))
        let made = try CloudSchema.record(record)
        #expect(made.recordType == kind.rawValue && made.recordID.zoneID.zoneName == "Questions")
        #expect(made.allKeys() == ["sealed"] && made.encryptedValues.allKeys() == ["sealed"])
        #expect(CloudSchema.read(made) == record)
    }

    @Test func aRecordOfAnotherFormIsSkipped() throws {
        #expect(CloudSchema.read(CKRecord(recordType: "Later", recordID: CloudSchema.id("a"))) == nil)
        let made = CKRecord(recordType: "Answer", recordID: CloudSchema.id("a"))
        #expect(CloudSchema.read(made) == nil)
        made.encryptedValues["sealed"] = Data("no list".utf8)
        #expect(CloudSchema.read(made) == nil)
    }

    @Test func aFailedSaveSaysWhatToDo() {
        let id = CloudSchema.id("a")
        func recovery(_ code: CKError.Code, _ info: [String: Any] = [:]) -> CloudRecovery? {
            CloudRecovery(from: CKError(code, userInfo: info), saving: id)
        }
        #expect(recovery(.serverRecordChanged) == .nameTaken && recovery(.zoneNotFound) == .makeZone)
        #expect(recovery(.zoneNotFound, [CKErrorUserDidResetEncryptedDataKey: true]) == .replaceZone)
        #expect(recovery(.userDeletedZone) == nil && recovery(.networkFailure) == nil)
        let inner = CKError(.serverRecordChanged)
        #expect(recovery(.partialFailure, [CKPartialErrorsByItemIDKey: [id: inner]]) == .nameTaken)
    }

    @Test func whatStopsEverythingIsToldFromOneRecordsTrouble() {
        #expect(
            CloudFailure(CKError(.requestRateLimited, userInfo: [CKErrorRetryAfterKey: 7.0]))
                == .unreachable(wait: .seconds(7.0)))
        for code in [CKError.Code.networkFailure, .notAuthenticated, .accountTemporarilyUnavailable] {
            #expect(CloudFailure(CKError(code)) == .unreachable())
        }
        #expect(CloudFailure(CKError(.userDeletedZone)) == .dataDeleted)
        let inner = CKError(.userDeletedZone)
        let partial = CKError(.partialFailure, userInfo: [CKPartialErrorsByItemIDKey: [CloudSchema.id("a"): inner]])
        #expect(CloudFailure(partial) == .dataDeleted)
        for code in [CKError.Code.serverRecordChanged, .invalidArguments, .quotaExceeded, .zoneNotFound] {
            #expect(CloudFailure(CKError(code)) == nil)
        }
    }

    @Test func aRecordThatFailsToLoadIsReadAgain() {
        let record = CKRecord(recordType: "Answer", recordID: CloudSchema.id("a"))
        let all = CloudSchema.loaded([.success(record), .failure(CKError(.unknownItem))])
        #expect(all.records == [record] && all.isWhole)
        let some = CloudSchema.loaded([.failure(CKError(.internalError)), .success(record)])
        #expect(some.records == [record] && !some.isWhole)
    }

    @Test func aChangedAccountIsTold() async throws {
        let cloud = AccountChanges.stream()
        NotificationCenter.default.post(name: .CKAccountChanged, object: nil)
        var changes = cloud.makeAsyncIterator()
        #expect(await changes.next() != nil)
    }

    // CloudKit ends a process that asks for a container its signature doesn't have.
    @Test func thisProcessHasNoContainer() { #expect(CloudKitQuestions.entitled() == nil) }
}
