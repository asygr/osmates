import Foundation
import OSMatesDomain

// A stopped Android machine's system disk is replaced whole, and its data stays (ADR-0299).
extension VirtualMachineSupervisor {
    public func updateAndroid(
        named name: String, from file: HandedFile, job: JobID,
        progress: @escaping @Sendable (HostText) async -> Void = { _ in }
    ) async throws -> MachineConfiguration {
        if let creation = try await library.creation(named: name) {
            throw ServiceError.creationExists(creation.name, interrupted: !isWorkedOn(creation.id))
        }
        // Refused before minutes of reading the file, and again in the machine's turn.
        _ = try await androidToUpdate(named: name)
        await progress("Checking \(host: file.name)")
        let system = try await library.androidUpdate(file) { _ in }

        let turn = Turn(machine: try await library.machine(named: name).id, kind: .settings)
        await waitForTurn(turn)
        let machine: MachineConfiguration
        do {
            let (found, current) = try await androidToUpdate(named: name)
            if let problem = AndroidUpdateProblem(from: current, to: system.image) {
                throw ServiceError.androidUpdateRefused(machine: found.name, problem)
            }
            machine = found
        } catch {
            endTurn(turn)
            throw error
        }
        updatingAndroid[machine.id] = job
        endTurn(turn)
        defer {
            updatingAndroid[machine.id] = nil
            append(.settingsChanged, for: machine.id, name: machine.name)
        }
        await progress("Saving \(host: machine.name) as a snapshot")
        let snapshot = try await takeSnapshot(
            of: machine, origin: .manual, named: try await snapshotName(before: system.image, of: machine),
            includingMemory: false, excepting: job)
        await progress("Replacing the Android of \(host: machine.name)")
        return try await library.updateAndroid(of: machine, to: system, named: file.name, savedAs: snapshot.id)
    }

    private func androidToUpdate(named name: String) async throws -> (MachineConfiguration, AndroidImage) {
        let machine = try await library.machine(named: name)
        guard let current = machine.source?.android else {
            throw ServiceError.androidUpdateRefused(machine: machine.name, .notAndroid)
        }
        try await refuseTemplate(machine)
        try refuseWhileBusy(machine.id, name: machine.name)
        if isActive(machine.id) {
            throw ServiceError.androidUpdateRefused(machine: machine.name, .running)
        }
        try await refuseHeldElsewhere(machine)
        // Its saved memory runs the Android it has.
        if let refusal = await suspendedRefusal(of: machine) { throw refusal }
        return (machine, current)
    }

    // A second update to a build, after a revert, finds the first one's name taken.
    private func snapshotName(before image: AndroidImage, of machine: MachineConfiguration) async throws -> String {
        let name = "Before Android \(image.version), build \(image.build)"
        let taken = Set(try await library.snapshots(of: machine).map(\.name))
        return (1...).lazy.map { $0 == 1 ? name : "\(name) (\($0))" }.first { !taken.contains($0) } ?? name
    }
}
