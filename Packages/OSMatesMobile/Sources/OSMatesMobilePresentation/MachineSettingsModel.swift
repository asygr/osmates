import Foundation
import OSMatesMobileApplication
import OSMatesMobileDomain
import Observation

// A change is on screen at once and goes to the Mac after a short quiet, one after the other. What the Mac refuses goes
// back to what it has.
@Observable
public final class MachineSettingsModel {
    public enum Page: Hashable, Sendable {
        case loading, shown
        case failed(MacFailure)
    }

    static let quiet = Duration.milliseconds(600)

    public let reference: MachineReference
    public private(set) var page = Page.loading
    // Why the last change wasn't taken.
    public var refusal: MacFailure?
    private var saved: MachineSettings?
    private var waiting = SettingsChange()
    private var underWay = SettingsChange()
    private var networkUnderWay: NetworkChange?
    // Waits for the quiet, then saves.
    private var saver: Task<Void, Never>?
    private var saving: Task<Void, Never>?
    private let library: LibraryModel
    private let clock: any Clock<Duration>

    public init(
        _ reference: MachineReference, in library: LibraryModel, clock: any Clock<Duration> = ContinuousClock()
    ) {
        self.reference = reference
        self.library = library
        self.clock = clock
    }

    public var settings: MachineSettings? {
        guard var settings = saved?.with(underWay.followed(by: waiting)) else { return nil }
        if let network = networkUnderWay?.network { settings.network?.setting.value = network }
        if let access = networkUnderWay?.internetAccess { settings.internetAccess?.setting.value = access }
        return settings
    }

    public var isSaving: Bool { !underWay.isEmpty || !waiting.isEmpty || networkUnderWay != nil }

    public func read() async {
        do throws(MacFailure) {
            saved = try await fresh()
            page = .shown
        } catch {
            if !Task.isCancelled, saved == nil { page = .failed(error) }
        }
    }

    private func fresh() async throws(MacFailure) -> MachineSettings {
        try await library.library.read(reference.macID) { [id = reference.machineID] link throws(MacFailure) in
            try await link.settings(of: id)
        }
    }

    public func change(_ change: SettingsChange) {
        waiting = waiting.followed(by: change)
        saveSoon()
    }

    private func saveSoon() {
        // What is under way takes it along, or saves it afterwards.
        guard saving == nil, networkUnderWay == nil else { return }
        saver?.cancel()
        saver = Task { [clock] in
            guard (try? await clock.sleep(for: Self.quiet)) != nil else { return }
            await save()
        }
    }

    // Also when the page goes away before the quiet is over. Until everything that waits is saved.
    public func save() async {
        let task =
            saving
            ?? Task {
                await sendWaiting()
                saving = nil
            }
        saving = task
        await task.value
    }

    private func sendWaiting() async {
        while !waiting.isEmpty, let settings = saved {
            (underWay, waiting) = (waiting, SettingsChange())
            do throws(MacFailure) {
                saved = try await send(underWay, over: settings)
            } catch {
                waiting = SettingsChange()
                refusal = error
                await read()
            }
            underWay = SettingsChange()
        }
    }

    // Somebody else changed something meanwhile, which is no reason to lose this change.
    private func send(
        _ change: SettingsChange, over settings: MachineSettings
    ) async throws(MacFailure) -> MachineSettings {
        do throws(MacFailure) {
            return try await send(change, tag: settings.tag)
        } catch {
            guard error.isRefusal(MacProblem.changedSinceShown) else { throw error }
            return try await send(change, tag: try await fresh().tag)
        }
    }

    private func send(_ change: SettingsChange, tag: String) async throws(MacFailure) -> MachineSettings {
        try await library.library.read(reference.macID) { [id = reference.machineID] link throws(MacFailure) in
            try await link.change(change, of: id, tag: tag)
        }
    }

    // The network decides what the machine can reach, so the Mac asks for a confirmation.
    public func change(_ change: NetworkChange, reason: String) async {
        guard networkUnderWay == nil else { return }
        networkUnderWay = change
        defer {
            networkUnderWay = nil
            if !waiting.isEmpty { saveSoon() }
        }
        // A change saved while the person confirms would make this tag an old one.
        saver?.cancel()
        await save()
        guard let tag = saved?.tag else { return }
        let key = OrderKey()
        do throws(MacFailure) {
            saved = try await library.library.confirming(reason, on: reference.macID) {
                [id = reference.machineID] link throws(MacFailure) in
                try await link.change(change, of: id, tag: tag, key: key)
            }
        } catch {
            if error != .keys(.cancelled) { refusal = error }
            await read()
        }
    }
}
