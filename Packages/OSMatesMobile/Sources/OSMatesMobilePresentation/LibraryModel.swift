import Foundation
import OSMatesMobileApplication
import OSMatesMobileDomain
import Observation

@Observable
public final class LibraryModel {
    public enum Phase: Hashable, Sendable {
        case loading, unreadable, empty
        // No Mac can be shown because of this one setting.
        case localNetworkOff
        case list
    }

    public private(set) var contents = MacLibrary.Contents.loading
    public let pictures: PictureModel
    public let questions: QuestionsModel
    public let transfers: FileTransfers
    let shells: any ShellOpening
    // Terminals with a shell in them. It ends with the connection to the Mac.
    var openShells = 0
    let library: MacLibrary
    // Orders on their way, by what they are about: a second tap sends nothing.
    private var sending: Set<Subject> = []
    // Failures the person has seen.
    private var seenJobs: Set<String> = []
    private var follower: Task<Void, Never>?
    // After the Macs or their questions changed.
    @ObservationIgnored var changed: () -> Void = {}

    public init(desk: QuestionDesk, shells: any ShellOpening) {
        library = desk.library
        pictures = PictureModel(library: library)
        questions = QuestionsModel(desk: desk)
        transfers = FileTransfers(library: library)
        self.shells = shells
        questions.listChanged = { [weak self] in self?.changed() }
    }

    // Once for the model's life: the library has one reader.
    public func start() {
        guard follower == nil else { return }
        questions.start()
        follower = Task { [library, weak self] in
            await library.start()
            for await contents in library.updates { self?.show(contents) }
        }
    }

    private func show(_ contents: MacLibrary.Contents) {
        self.contents = contents
        guard case .macs(let macs) = contents else { return }
        pictures.keep(of: macs)
        questions.show(macs)
    }

    public func stop() async {
        follower?.cancel()
        transfers.cancelAll()
        await questions.stop()
        await library.stop()
    }

    var isWorking: Bool { transfers.isBusy || openShells > 0 }

    public var macs: [MacSnapshot] { if case .macs(let macs) = contents { macs } else { [] } }

    // Nil until the list of Macs is read.
    public var macIDs: Set<String>? { if case .macs(let macs) = contents { Set(macs.map(\.id)) } else { nil } }

    public var phase: Phase {
        switch contents {
        case .loading: .loading
        case .unreadable: .unreadable
        case .macs(let macs) where macs.isEmpty: .empty
        case .macs(let macs) where macs.allSatisfy { $0.machines == nil && $0.state.failure == .localNetworkDenied }:
            .localNetworkOff
        case .macs: .list
        }
    }

    // While searching, only Macs with a match.
    public func sections(matching search: String) -> [MacSection] {
        let sections = macs.map { MacSection($0, search: search) }
        guard !search.trimmingCharacters(in: .whitespaces).isEmpty else { return sections }
        return sections.filter { $0.machines?.isEmpty == false }
    }

    public func mac(_ id: String) -> MacSnapshot? { macs.first { $0.id == id } }

    // Nil when it is gone, or nothing was read yet.
    public func machine(_ reference: MachineReference) -> MachineSummary? {
        mac(reference.macID)?.machines?.first { $0.id == reference.machineID }
    }

    // Nil when the machine or its Mac is gone.
    public func mark(of reference: MachineReference) -> ReadMark? {
        mac(reference.macID)?.mark(of: reference.machineID)
    }

    // MARK: - Orders

    private struct Subject: Hashable {
        var macID: String
        // Nil for a new machine.
        var id: String?
    }

    private static func subject(of request: ActionModel.Request) -> Subject {
        switch request.order {
        case .machine(let id, _), .resumeCreation(let id), .deleteCreation(let id, _), .cancelJob(let id):
            Subject(macID: request.macID, id: id)
        case .create: Subject(macID: request.macID)
        }
    }

    func beginSending(_ request: ActionModel.Request) -> Bool { sending.insert(Self.subject(of: request)).inserted }
    func endSending(_ request: ActionModel.Request) { sending.remove(Self.subject(of: request)) }

    public func isSending(to id: String?, on macID: String) -> Bool { sending.contains(Subject(macID: macID, id: id)) }

    public func rename(_ reference: MachineReference, to name: String) async throws(MacFailure) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try await library.read(reference.macID) { [id = reference.machineID] link throws(MacFailure) in
            try await link.change(SettingsChange(name: name), of: id, tag: try await link.settings(of: id).tag)
        }
    }

    // Whether what the Mac said last holds now. Nothing can be asked of a Mac that isn't there.
    public func isCurrent(_ macID: String) -> Bool { mac(macID)?.isCurrent == true }

    // What goes on with a machine, or how the last of it failed until the person has seen it. What went on when the Mac
    // was last seen says nothing about now.
    public func job(of reference: MachineReference) -> MacJob? {
        guard isCurrent(reference.macID) else { return nil }
        return mac(reference.macID)?.job(of: reference.machineID).flatMap { seenJobs.contains($0.id) ? nil : $0 }
    }

    public func seen(_ job: MacJob) { seenJobs.insert(job.id) }

    public func retry(_ macID: String) async { await library.retry(macID) }

    public func retryAll() async {
        guard contents != .unreadable else { return await library.start() }
        for mac in macs { await library.retry(mac.id) }
    }

    public func remove(_ macID: String) async throws -> MacLibrary.Removal { try await library.remove(macID) }

    public func enterBackground() async { await library.enterBackground() }
    public func enterForeground() async {
        await library.enterForeground()
        await questions.refresh()
    }
}
