import Foundation
import OSMatesMobileApplication
import OSMatesMobileDomain
import Observation

// One recorded session: its steps, and the one that is looked at.
@Observable
public final class RecordingModel {
    public enum Page: Hashable, Sendable {
        case loading, shown
        case failed(MacFailure)
    }

    public enum Picture: Hashable, Sendable {
        case none, loading
        case shown(Data)
        case failed(MacFailure)
    }

    private static let keptPictures = 12

    public let recording: Recording
    public let machine: MachineReference
    public private(set) var page = Page.loading
    public private(set) var steps: [RecordingStep] = []
    public private(set) var currentID: String?
    public private(set) var picture = Picture.none
    private var next: String?
    private var reading: Task<Void, Never>?
    private var pictures: [String: Data] = [:]
    private var order: [String] = []
    private let library: LibraryModel

    public init(_ recording: Recording, of machine: MachineReference, in library: LibraryModel) {
        self.recording = recording
        self.machine = machine
        self.library = library
    }

    private var reference: RecordingReference { RecordingReference(recording.id, of: machine) }
    public var hasMore: Bool { next != nil }
    public var current: RecordingStep? { steps.first { $0.id == currentID } }
    public var hasVideo: Bool { !recording.videos.isEmpty }
    // A video shows the step. Any other has a picture at most.
    public var showsVideo: Bool { hasVideo && (current == nil || current?.place != nil) }

    public func number(of videoID: String) -> Int? {
        recording.videos.firstIndex { $0.id == videoID }.map { $0 + 1 }
    }

    public func video(after videoID: String) -> String? {
        guard let number = number(of: videoID), recording.videos.indices.contains(number) else { return nil }
        return recording.videos[number].id
    }

    public func read() async {
        guard page != .shown else { return }
        do throws(MacFailure) {
            let first = try await read(after: nil)
            (steps, next) = (first.steps, first.next)
            page = .shown
            if !hasVideo, let step = steps.first(where: { $0.pictureID != nil }) ?? steps.first {
                await choose(step.id)
            }
        } catch {
            if !Task.isCancelled { page = .failed(error) }
        }
    }

    // One at a time, whoever asks.
    public func readMore() async {
        if let reading { return await reading.value }
        guard let next else { return }
        let task = Task {
            if let more = try? await read(after: next) {
                steps += more.steps
                self.next = more.next
            }
        }
        reading = task
        await task.value
        reading = nil
    }

    private func read(after cursor: String?) async throws(MacFailure) -> RecordingStepPage {
        try await library.library.read(machine.macID) { [reference] link throws(MacFailure) in
            try await link.steps(of: reference, after: cursor)
        }
    }

    // MARK: - The step that is looked at

    private var index: Int? { currentID.flatMap { id in steps.firstIndex { $0.id == id } } }
    public var canGoBack: Bool { (index ?? 0) > 0 }
    public var canGoOn: Bool { index.map { $0 + 1 < steps.count || hasMore } ?? !steps.isEmpty }

    // Gives the video that shows it, and where. Nil when none does.
    @discardableResult
    public func choose(_ id: String) async -> VideoPlace? {
        guard let step = steps.first(where: { $0.id == id }) else { return nil }
        currentID = id
        if !hasVideo || step.place == nil { await loadPicture(of: step) }
        return currentID == id && hasVideo ? step.place : nil
    }

    public func goBack() async -> VideoPlace? {
        guard let index, index > 0 else { return nil }
        return await choose(steps[index - 1].id)
    }

    public func goOn() async -> VideoPlace? {
        let index = index.map { $0 + 1 } ?? 0
        if index >= steps.count { await readMore() }
        guard steps.indices.contains(index) else { return nil }
        return await choose(steps[index].id)
    }

    // The video plays on, and the step it shows comes with it.
    public func played(to place: VideoPlace) async {
        let ofVideo = steps.filter { $0.place?.videoID == place.videoID }
        // A little early, for a seek that lands just before its step.
        let shown = ofVideo.last { $0.place.map { $0.second <= place.second + 0.05 } ?? false }
        if let shown, shown.id != currentID { currentID = shown.id }
        if ofVideo.isEmpty || steps.last?.id == shown?.id { await readMore() }
    }

    private func loadPicture(of step: RecordingStep) async {
        guard let id = step.pictureID else {
            picture = .none
            return
        }
        if let known = pictures[id] {
            picture = .shown(known)
            return
        }
        picture = .loading
        let new: Picture
        do throws(MacFailure) {
            let loaded = try await library.library.read(machine.macID) { [reference] link throws(MacFailure) in
                try await link.picture(id, of: reference)
            }
            pictures[id] = loaded.png
            order.append(id)
            if order.count > Self.keptPictures { pictures[order.removeFirst()] = nil }
            new = .shown(loaded.png)
        } catch {
            new = .failed(error)
        }
        if currentID == step.id { picture = new }
    }

    // MARK: - The videos

    // A part of the file, for the system's player.
    public func video(_ id: String, bytes: Range<Int64>, tag: String?) async throws(MacFailure) -> MediaPart {
        try await library.library.read(machine.macID) { [reference] link throws(MacFailure) in
            try await link.video(id, of: reference, bytes: bytes, tag: tag)
        }
    }
}
