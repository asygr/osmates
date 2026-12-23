import Foundation
import OSMatesApplication
import OSMatesStorage
import Testing

@Suite struct FileCloudQuestionStoreTests {
    @Test func keepsWhatWasWritten() throws {
        let folder = FileRemoteStoreTests.folder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let store = FileCloudQuestionStore(folder: folder)
        #expect(try store.load() == CloudQuestionBook())
        var book = CloudQuestionBook(account: "account", cursor: Data([1, 2]))
        book.written["apr-1"] = .init(
            readers: "digest", isClosed: true, until: Date(timeIntervalSince1970: 1_800_000_000))
        try store.save(book)
        #expect(try FileCloudQuestionStore(folder: folder).load() == book)
    }
}
