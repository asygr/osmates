import Foundation
import OSMatesMobileApplication
import OSMatesMobileDomain
import Observation

@Observable
public final class NewMachineModel: Identifiable {
    public enum Page: Hashable, Sendable {
        case loading, shown
        case failed(MacFailure)
    }

    // A password with a mistake in it can't be read back.
    public enum Lack: Hashable, Sendable { case system, name, password, repeatedPassword }

    public private(set) var page = Page.loading
    public private(set) var systems: [CatalogSystem] = []
    public private(set) var estimate: SpaceEstimate?
    public var macID: String { didSet { if macID != oldValue { forget() } } }
    public var systemID: String? { didSet { if systemID != oldValue { take(system) } } }
    public var name = ""
    public var userName = ""
    public var password = ""
    public var passwordAgain = ""
    public var cpuCount: Int64 = 0
    public var memoryBytes: Int64 = 0
    public var diskBytes: Int64 = 0
    // The name this model gave, which another system may replace.
    private var givenName = ""
    private let library: LibraryModel

    public init(on macID: String, in library: LibraryModel) {
        self.macID = macID
        self.library = library
    }

    public var macs: [MacSnapshot] { library.macs.filter { $0.state.isConnected && $0.can(.createMachines) } }

    public var system: CatalogSystem? { systems.first { $0.id == systemID } }

    public var lack: Lack? {
        guard let system, system.isAvailable else { return .system }
        if name.trimmingCharacters(in: .whitespaces).isEmpty { return .name }
        guard system.password != .notAsked else { return nil }
        if system.password == .required, password.isEmpty { return .password }
        return password == passwordAgain ? nil : .repeatedPassword
    }

    private func forget() {
        (page, systems, systemID, estimate) = (.loading, [], nil, nil)
    }

    public func read() async {
        let macID = macID
        do throws(MacFailure) {
            let systems = try await library.library.read(macID) { link throws(MacFailure) in try await link.systems() }
            guard macID == self.macID else { return }
            self.systems = systems
            page = .shown
            if system == nil { systemID = systems.first(where: \.isAvailable)?.id }
        } catch {
            if !Task.isCancelled, macID == self.macID { page = .failed(error) }
        }
    }

    private func take(_ system: CatalogSystem?) {
        estimate = nil
        guard let system else { return }
        cpuCount = system.cpuCount?.usual ?? 0
        memoryBytes = system.memoryBytes?.usual ?? 0
        diskBytes = system.diskBytes?.usual ?? 0
        guard name.isEmpty || name == givenName else { return }
        givenName = freeName(like: system.title)
        name = givenName
    }

    private func freeName(like title: String) -> String {
        let mac = library.mac(macID)
        let taken = Set(
            ((mac?.machines ?? []).map(\.name) + (mac?.creations ?? []).map(\.name)).map { $0.lowercased() })
        var name = title
        var number = 2
        while taken.contains(name.lowercased()) {
            name = "\(title) \(number)"
            number += 1
        }
        return name
    }

    // Without an estimate the sheet has a row less.
    public func readEstimate() async {
        guard let system, !system.isTemplate else { return }
        let bytes = system.diskBytes == nil ? nil : diskBytes
        let read = try? await library.library.read(macID) { [id = system.id] link throws(MacFailure) in
            try await link.estimate(of: id, diskBytes: bytes)
        }
        if system.id == systemID, !Task.isCancelled { estimate = read }
    }

    // A template is cloned.
    public var order: MacOrder? {
        guard lack == nil, let system else { return nil }
        let name = name.trimmingCharacters(in: .whitespaces)
        if system.isTemplate { return system.templateID.map { .machine($0, .clone(CloneOrder(name: name))) } }
        return .create(
            NewMachine(
                systemID: system.id, name: name, cpuCount: system.cpuCount.map { _ in Int(cpuCount) },
                memoryBytes: system.memoryBytes.map { _ in memoryBytes },
                diskBytes: system.diskBytes.map { _ in diskBytes },
                userName: system.takesUserName && !userName.isEmpty ? userName : nil,
                password: system.password == .notAsked || password.isEmpty ? nil : password))
    }
}
