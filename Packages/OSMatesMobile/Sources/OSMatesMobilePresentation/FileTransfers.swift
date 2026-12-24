import Foundation
import OSMatesMobileApplication
import OSMatesMobileDomain
import Observation

// The files on their way to and from machines, whichever page is open. A Mac carries one at a time.
@Observable
public final class FileTransfers {
    public struct Transfer: Hashable, Sendable, Identifiable {
        public enum Direction: Hashable, Sendable { case toMachine, fromMachine }

        public enum State: Hashable, Sendable {
            case waiting, running
            // The copy on this device of a file that came from a machine.
            case arrived(URL)
            case failed(TransferFailure)
        }

        public var id = UUID()
        public var machine: MachineReference
        // The folder it goes to or comes from.
        public var place: MachinePlace
        public var name: String
        public var direction: Direction
        public var progress = TransferProgress()
        public var state = State.waiting

        public var isUnderWay: Bool { state == .waiting || state == .running }

        public var canRetry: Bool {
            guard case .failed = state else { return false }
            return direction == .fromMachine || isCopied
        }

        fileprivate var key = OrderKey()
        fileprivate var file: URL
        // Whole, so that no half a copy is sent.
        fileprivate var isCopied = false
    }

    public private(set) var all: [Transfer] = []
    // Changes when a file was written into a machine.
    public private(set) var sentCount = 0
    private let library: MacLibrary
    private let folder: URL
    private var workers: [String: Task<Void, Never>] = [:]
    private var running: [UUID: Task<Void, Never>] = [:]

    init(library: MacLibrary, folder: URL = .temporaryDirectory.appending(path: "Transfers")) {
        self.library = library
        self.folder = folder.appending(path: UUID().uuidString)
    }

    public func transfers(of machine: MachineReference) -> [Transfer] { all.filter { $0.machine == machine } }

    public var isBusy: Bool { all.contains(where: \.isUnderWay) }

    // MARK: - Asking

    // `file` can be the document of another app, so it is copied before it is sent.
    public func send(_ file: URL, to place: MachinePlace, of machine: MachineReference) {
        let transfer = add(file.lastPathComponent, .toMachine, place, machine)
        let copy = transfer.file
        Task {
            guard await Self.copy(file, to: copy) else { return fail(transfer.id, .fileUnavailable) }
            copied(transfer.id)
        }
    }

    // One the app wrote for this alone, which goes with it.
    public func send(own file: URL, to place: MachinePlace, of machine: MachineReference) {
        let transfer = add(file.lastPathComponent, .toMachine, place, machine)
        guard Self.move(file, to: transfer.file) else { return fail(transfer.id, .fileUnavailable) }
        copied(transfer.id)
    }

    public func get(_ file: MachineFile, from place: MachinePlace, of machine: MachineReference) {
        guard !all.contains(where: { $0.isUnderWay && $0.isOf(file, place, machine) }) else { return }
        for old in all where old.isOf(file, place, machine) { remove(old.id) }
        var transfer = add(file.name, .fromMachine, place, machine)
        transfer.progress.total = file.sizeBytes
        replace(transfer)
        go(on: machine.macID)
    }

    public func transfer(of file: MachineFile, in place: MachinePlace, of machine: MachineReference) -> Transfer? {
        all.last { $0.isOf(file, place, machine) }
    }

    // Goes on where it stopped when it comes from a machine. A file that couldn't be read is chosen again instead.
    public func retry(_ id: UUID) {
        guard var transfer = self[id], transfer.canRetry else { return }
        transfer.state = .waiting
        // The same key after a lost answer: the machine gets the file once.
        if case .failed(.mac(let failure)) = self[id]?.state, !failure.isWithoutAnswer { transfer.key = OrderKey() }
        replace(transfer)
        go(on: transfer.machine.macID)
    }

    // Stops it, and forgets it with the copy on this device.
    public func remove(_ id: UUID) {
        running[id]?.cancel()
        guard let transfer = self[id] else { return }
        all.removeAll { $0.id == id }
        try? FileManager.default.removeItem(at: transfer.file.deletingLastPathComponent())
    }

    func cancelAll() {
        for transfer in all { remove(transfer.id) }
    }

    // MARK: - Doing

    private subscript(id: UUID) -> Transfer? { all.first { $0.id == id } }

    private func replace(_ transfer: Transfer) {
        if let index = all.firstIndex(where: { $0.id == transfer.id }) { all[index] = transfer }
    }

    private func add(
        _ name: String, _ direction: Transfer.Direction, _ place: MachinePlace, _ machine: MachineReference
    ) -> Transfer {
        let id = UUID()
        // The name is what the share sheet shows, so each has a folder of its own. A machine can name a file as no
        // folder here can.
        let safe = name.replacing("/", with: ":")
        let file = folder.appending(path: id.uuidString).appending(path: safe, directoryHint: .notDirectory)
        try? FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let transfer = Transfer(
            id: id, machine: machine, place: place, name: name, direction: direction, file: file)
        all.append(transfer)
        return transfer
    }

    private func copied(_ id: UUID) {
        guard var transfer = self[id] else { return }
        transfer.isCopied = true
        replace(transfer)
        go(on: transfer.machine.macID)
    }

    private func fail(_ id: UUID, _ failure: TransferFailure) {
        guard var transfer = self[id] else { return }
        transfer.state = .failed(failure)
        replace(transfer)
    }

    private func go(on macID: String) {
        guard workers[macID] == nil else { return }
        workers[macID] = Task {
            while let next = all.first(where: { $0.machine.macID == macID && $0.isReady }) {
                let task = Task { await carry(next) }
                running[next.id] = task
                await task.value
                running[next.id] = nil
            }
            workers[macID] = nil
        }
    }

    private func carry(_ next: Transfer) async {
        var transfer = next
        transfer.state = .running
        replace(transfer)
        let (id, file) = (next.id, next.file)
        let (steps, step) = AsyncStream.makeStream(of: TransferProgress.self, bufferingPolicy: .bufferingNewest(1))
        let follower = Task {
            for await progress in steps {
                guard var transfer = self[id], transfer.state == .running else { continue }
                transfer.progress = progress
                replace(transfer)
                // Often enough for a bar.
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        defer { step.finish() }
        do throws(TransferFailure) {
            let link = try await link(to: next.machine.macID)
            switch next.direction {
            case .toMachine:
                _ = try await link.upload(
                    file, named: next.name, to: next.place, of: next.machine.machineID, key: next.key
                ) { step.yield($0) }
                guard self[id] != nil else { return }
                remove(id)
                sentCount += 1
            case .fromMachine:
                try await link.download(
                    next.place.appending(next.name), of: next.machine.machineID, to: file,
                    continuing: next.progress.tag
                ) { step.yield($0) }
                step.finish()
                await follower.value
                guard var transfer = self[id] else { return }
                transfer.state = .arrived(file)
                replace(transfer)
            }
        } catch {
            step.finish()
            await follower.value
            fail(id, error)
        }
    }

    private func link(to macID: String) async throws(TransferFailure) -> any MacLink {
        do throws(MacFailure) { return try await library.link(to: macID) } catch { throw .mac(error) }
    }

    @concurrent private nonisolated static func copy(_ file: URL, to copy: URL) async -> Bool {
        let isOutside = file.startAccessingSecurityScopedResource()
        defer { if isOutside { file.stopAccessingSecurityScopedResource() } }
        var isDone = false
        // A document in iCloud Drive is fetched first.
        NSFileCoordinator().coordinate(readingItemAt: file, options: .withoutChanges, error: nil) { file in
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false), isDirectory: &isFolder),
                !isFolder.boolValue
            else { return }
            isDone = (try? FileManager.default.copyItem(at: file, to: copy)) != nil
        }
        return isDone
    }

    private static func move(_ file: URL, to place: URL) -> Bool {
        (try? FileManager.default.moveItem(at: file, to: place)) != nil
    }
}

extension FileTransfers.Transfer {
    fileprivate var isReady: Bool { state == .waiting && (direction == .fromMachine || isCopied) }

    fileprivate func isOf(_ file: MachineFile, _ place: MachinePlace, _ machine: MachineReference) -> Bool {
        direction == .fromMachine && name == file.name && self.place == place && self.machine == machine
    }
}
