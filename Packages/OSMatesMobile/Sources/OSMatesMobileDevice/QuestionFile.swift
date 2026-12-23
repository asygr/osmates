import Foundation
import OSMatesMobileApplication
import OSMatesMobileDomain

public actor QuestionFile: QuestionStore {
    private let file: KeptFile<KeptQuestions>

    public init(folder: URL) { file = KeptFile(url: folder.appending(path: "Questions.json")) }

    public func load() throws -> KeptQuestions { try file.load() ?? KeptQuestions() }
    public func save(_ kept: KeptQuestions) throws { try file.save(kept) }
}
