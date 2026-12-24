import Foundation
import OSMatesDomain
import Synchronization

// What changed on this Mac, for devices that follow it and go on where they stopped (docs/remote-protocol.md
// section 6).
public final class DeviceEventLog: MachineEventSink {
    public static let kept = 2000

    private struct State {
        var items: [(number: UInt64, event: ServedEvent)] = []
        var last: UInt64 = 0
        // The newest that any device read, or was told to go on after.
        var read: UInt64 = 0
        var creations: Set<VirtualMachineID> = []
        // What each device was last known to read of this Mac.
        var macs: [RemoteDeviceID: MacDescription] = [:]
        var toldJobs: [JobID: (at: ContinuousClock.Instant, isLate: Bool)] = [:]
        var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    }

    // Numbers start again with each osmatesd, so an ID says whose it is.
    private let run: String
    private let state = Mutex(State())

    public init(run: String = String(UUID().uuidString.lowercased().prefix(8))) {
        self.run = run
    }

    public func add(_ event: ServedEvent) {
        let waiting = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            // Nobody has read the same one yet.
            if let newest = state.items.last, newest.event == event, newest.number > state.read { return [] }
            state.last += 1
            state.items.append((state.last, event))
            state.items.removeFirst(max(0, state.items.count - Self.kept))
            defer { state.waiters = [:] }
            return Array(state.waiters.values)
        }
        for waiter in waiting { waiter.resume() }
    }

    // This Mac's name, addresses, volumes and what it does say nothing when they change, so each wait for events looks.
    public func note(_ mac: MacDescription, for device: RemoteDeviceID) {
        guard let before = state.withLock({ $0.macs.updateValue(mac, forKey: device) }), before != mac else { return }
        add(ServedEvent(.macChanged))
    }

    // A job's steps come many times a second: one event each second tells of them, and of the last one too.
    public func note(_ change: JobChange) {
        let id = change.status.id
        let wait = state.withLock { state -> Duration? in
            guard !change.status.state.isFinal else {
                state.toldJobs[id] = nil
                return .zero
            }
            let now = ContinuousClock.now
            guard let told = state.toldJobs[id], now - told.at < .seconds(1) else {
                state.toldJobs[id] = (now, false)
                return .zero
            }
            guard !told.isLate else { return nil }
            state.toldJobs[id] = (told.at, true)
            return .seconds(1) - (now - told.at)
        }
        guard let wait else { return }
        guard wait > .zero else { return tell(change) }
        Task {
            try? await Task.sleep(for: wait)
            let isDue = state.withLock { state in
                guard state.toldJobs[id]?.isLate == true else { return false }
                state.toldJobs[id] = (.now, false)
                return true
            }
            if isDue { tell(change) }
        }
    }

    private func tell(_ change: JobChange) {
        add(ServedEvent(.jobChanged, machine: change.machine, job: change.status.id))
        if let machine = change.machine { add(ServedEvent(.machineChanged, machine: machine, changed: [.summary])) }
    }

    public nonisolated func note(_ event: VirtualMachineEvent) {
        let id = event.machine
        switch event.kind {
        case .creationStarted, .creationInterrupted:
            state.withLock { _ = $0.creations.insert(id) }
            add(ServedEvent(.creationChanged, creation: id))
        case .created:
            if state.withLock({ $0.creations.remove(id) }) != nil {
                add(ServedEvent(.creationChanged, creation: id))
            }
            add(ServedEvent(.machineCreated, machine: id))
        case .deleted:
            if state.withLock({ $0.creations.remove(id) }) != nil {
                add(ServedEvent(.creationChanged, creation: id))
            }
            add(ServedEvent(.machineDeleted, machine: id))
        default: add(ServedEvent(.machineChanged, machine: id, changed: Self.parts(event.kind)))
        }
    }

    private static func parts(_ kind: VirtualMachineEvent.Kind) -> [ServedEvent.Part] {
        switch kind {
        case .snapshotsChanged, .automaticSnapshotFailed, .retentionFailed: [.snapshots]
        case .settingsChanged, .egressChanged, .diskGrown: [.settings, .summary]
        case .renamed, .hostNameChanged: [.summary, .settings]
        case .displayChanged: [.displays]
        case .controlStarted, .controlEnded: [.agent, .summary, .activity, .recordings]
        case .controlPaused, .controlResumed, .personTookControl:
            [.agent, .summary, .activity]
        default: [.summary]
        }
    }

    public func events(after last: String?, waiting wait: Duration) async -> ServedEvents {
        guard let last else { return page(after: nil) }
        guard let number = number(of: last) else {
            var page = page(after: nil)
            page.isResync = true
            return page
        }
        let first = page(after: number)
        guard first.items.isEmpty, !first.isResync, wait > .zero else { return first }
        await change(after: number, within: wait)
        return page(after: number)
    }

    private func number(of id: String) -> UInt64? {
        let parts = id.split(separator: "-")
        guard parts.count == 2, parts[0] == run else { return nil }
        return UInt64(parts[1])
    }

    private func page(after number: UInt64?) -> ServedEvents {
        state.withLock { state in
            func id(_ number: UInt64) -> String { "\(run)-\(number)" }
            let oldest = state.items.first?.number ?? state.last + 1
            guard let number, number <= state.last, number + 1 >= oldest else {
                state.read = state.last
                return ServedEvents(isResync: number != nil, items: [], next: id(state.last))
            }
            state.read = state.last
            let items = state.items.filter { $0.number > number }
                .map { ServedEvents.Item(id: id($0.number), event: $0.event) }
            return ServedEvents(isResync: false, items: items, next: id(state.last))
        }
    }

    private func change(after number: UInt64, within wait: Duration) async {
        let waiter = UUID()
        let timer = Task {
            try? await Task.sleep(for: wait)
            wake(waiter)
        }
        defer { timer.cancel() }
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let isOver = state.withLock { state in
                    guard state.last == number, !Task.isCancelled else { return true }
                    state.waiters[waiter] = continuation
                    return false
                }
                if isOver { continuation.resume() }
            }
        } onCancel: {
            wake(waiter)
        }
    }

    private func wake(_ waiter: UUID) {
        state.withLock { $0.waiters.removeValue(forKey: waiter) }?.resume()
    }
}
