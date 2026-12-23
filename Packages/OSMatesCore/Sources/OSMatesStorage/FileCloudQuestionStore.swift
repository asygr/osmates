import Foundation
import OSMatesApplication
import OSMatesDomain

// What osmatesd wrote to iCloud, beside Remote's other files: names and digests, and no question.
public struct FileCloudQuestionStore: CloudQuestionStore {
    public let folder: URL

    public init(folder: URL = FileRemoteStore.defaultFolder) {
        self.folder = folder
    }

    var file: URL { folder.appending(path: "cloud-questions.json") }

    private var record: JSONRecordFile {
        JSONRecordFile(
            file: file, formatting: [.sortedKeys, .withoutEscapingSlashes], isoDates: true, folderPermissions: 0o700)
    }

    public func load() throws -> CloudQuestionBook { try record.read(CloudQuestionBook.self) ?? CloudQuestionBook() }

    public func save(_ book: CloudQuestionBook) throws { try record.write(book) }
}
