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
    let library: MacLibrary
    private var follower: Task<Void, Never>?

    public init(library: MacLibrary) {
        self.library = library
        pictures = PictureModel(library: library)
    }

    // Once for the model's life: the library has one reader.
    public func start() {
        guard follower == nil else { return }
        follower = Task { [library, weak self] in
            await library.start()
            for await contents in library.updates { self?.show(contents) }
        }
    }

    private func show(_ contents: MacLibrary.Contents) {
        self.contents = contents
        if case .macs(let macs) = contents { pictures.keep(of: macs) }
    }

    public func stop() async {
        follower?.cancel()
        await library.stop()
    }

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

    // Nil when the machine or its Mac is gone.
    public func mark(of reference: MachineReference) -> ReadMark? {
        mac(reference.macID)?.mark(of: reference.machineID)
    }

    public func retry(_ macID: String) async { await library.retry(macID) }

    public func retryAll() async {
        guard contents != .unreadable else { return await library.start() }
        for mac in macs { await library.retry(mac.id) }
    }

    public func remove(_ macID: String) async throws -> MacLibrary.Removal { try await library.remove(macID) }

    public func enterBackground() async { await library.enterBackground() }
    public func enterForeground() async { await library.enterForeground() }
}
