import OSMatesMobileApplication
import OSMatesMobileDomain
import Observation

@Observable
public final class MachineModel {
    public enum Page: Hashable, Sendable {
        case loading
        case shown(MachineSummary)
        // The Mac has no such machine, or this device no such Mac.
        case gone
        // Nothing was read of the machine yet, and why nothing can be now.
        case unreachable(MacNotice)
    }

    public let reference: MachineReference
    public private(set) var details: MachineDetails?
    public private(set) var usage: MachineUsage?
    // The Mac's answer to the last read. A machine that moved can come back.
    private var isRefused = false
    private let library: LibraryModel

    public init(_ reference: MachineReference, in library: LibraryModel) {
        self.reference = reference
        self.library = library
    }

    public var page: Page {
        guard case .macs = library.contents else { return .loading }
        guard !isRefused, let mac = library.mac(reference.macID) else { return .gone }
        if let machines = mac.machines {
            return machines.first { $0.id == reference.machineID }.map { .shown($0) } ?? .gone
        }
        // The list is read again, and the page stays meanwhile.
        if let details { return .shown(details.summary) }
        return MacSection(mac).notice.map { .unreachable($0) } ?? .loading
    }

    public var summary: MachineSummary? { if case .shown(let summary) = page { summary } else { nil } }

    public func read() async {
        do throws(MacFailure) {
            details = try await library.library.read(reference.macID) {
                [id = reference.machineID] link throws(MacFailure) in
                try await link.machine(id)
            }
            isRefused = false
        } catch {
            guard !Task.isCancelled else { return }
            if case .refused(let problem) = error, problem.code == MacProblem.noSuchMachine { isRefused = true }
            return
        }
        // It can take seconds, so the page doesn't wait. Without it the page has one row less.
        usage =
            (try? await library.library.read(reference.macID) { [id = reference.machineID] link throws(MacFailure) in
                try await link.usage(of: id)
            }) ?? usage
    }
}
