import Foundation
import OSMatesMobileApplication
import OSMatesMobileDomain
import Observation

// A machine's recorded sessions.
@Observable
public final class RecordingsModel {
    public enum Page: Hashable, Sendable {
        case loading, shown
        case failed(MacFailure)
    }

    public let reference: MachineReference
    public private(set) var page = Page.loading
    public private(set) var recordings: [Recording] = []
    public private(set) var isRecording = false
    private var next: String?
    private let library: LibraryModel

    public init(_ reference: MachineReference, in library: LibraryModel) {
        self.reference = reference
        self.library = library
    }

    public var hasMore: Bool { next != nil }

    public func read() async {
        do throws(MacFailure) {
            let first = try await read(after: nil)
            (recordings, next, isRecording) = (first.recordings, first.next, first.isRecording)
            page = .shown
        } catch {
            if !Task.isCancelled, page != .shown { page = .failed(error) }
        }
    }

    public func readMore() async {
        guard let next, let more = try? await read(after: next), self.next == next else { return }
        recordings += more.recordings.filter { new in !recordings.contains { $0.id == new.id } }
        self.next = more.next
    }

    private func read(after cursor: String?) async throws(MacFailure) -> RecordingPage {
        try await library.library.read(reference.macID) { [id = reference.machineID] link throws(MacFailure) in
            try await link.recordings(of: id, after: cursor)
        }
    }
}
