import Foundation
import OSMatesDomain

// Installs an app in a running Android machine through its own package manager, in one session for all its APK files.
struct AppInstall: Sendable {
    let service: any VirtualMachineService
    let host: any HostFileSystem
    let note: FollowedProcess.Note

    static let maximumFiles = 256

    func install(
        _ files: [String], in machine: VirtualMachineStatus, progress: @escaping FileTransfers.Progress
    ) async throws -> AppInstallResult {
        guard try await service.info(of: machine.id.description).configuration?.operatingSystem == .android else {
            throw ServiceError.invalidGuestRequest("\(machine.name) does not run Android.")
        }
        let sizes = try sizes(of: files)
        let total = sizes.reduce(0, +)
        try await service.waitForGuest(machine.id, rule: .exec, note: note)
        let created = try await package(["install-create", "-S", "\(total)"], in: machine)
        guard let session = Self.session(in: created) else {
            throw ServiceError.guestRequestFailed("Android opened no install session: \(created)")
        }
        do {
            var sent: UInt64 = 0
            for (index, (file, size)) in zip(files, sizes).enumerated() {
                let name = URL(filePath: file).lastPathComponent
                let before = sent
                let write = ["install-write", "-S", "\(size)", session, "\(index).apk", "-"]
                let source = try host.openFile(file)
                let channel: FollowedProcess
                do {
                    channel = try await service.startFollowing(
                        GuestProcessRequest(Self.manager + write, takesInput: true), in: machine.id,
                        machine: machine.name, note: note)
                } catch {
                    await source.cancel()
                    throw error
                }
                sent += try await GuestArchiveStream.send(
                    source, to: channel, failure: "Android did not take \(name)"
                ) { written in
                    await progress(
                        JobProgress(
                            fraction: min(1, Double(before + written) / Double(total)),
                            message: "Copying \(host: name)"))
                }
            }
            await progress(JobProgress(message: "Installing in \(host: machine.name)"))
            _ = try await package(["install-commit", session], in: machine)
            return AppInstallResult(files: files.count, bytes: sent)
        } catch {
            // Android keeps an open session's files; a cancelled job closes it too.
            await Task { _ = try? await package(["install-abandon", session], in: machine) }.value
            throw error
        }
    }

    private static let manager = ["cmd", "package"]

    private func sizes(of files: [String]) throws -> [UInt64] {
        guard (1...Self.maximumFiles).contains(files.count) else {
            throw ServiceError.invalidGuestRequest("An app is 1 to \(Self.maximumFiles) APK files.")
        }
        return try files.map { file in
            guard let item = try host.item(at: file) else {
                throw ServiceError.invalidGuestRequest("\(file) does not exist on this Mac.")
            }
            guard item.kind == .file, item.size > 0, file.lowercased().hasSuffix(".apk") else {
                throw ServiceError.invalidGuestRequest("\(file) is not an APK file.")
            }
            return item.size
        }
    }

    // What the package manager said, or its reason as the error.
    private func package(_ arguments: [String], in machine: VirtualMachineStatus) async throws -> String {
        let result = try await service.run(
            GuestCommand(Self.manager + arguments, timeout: .seconds(15 * 60)), in: machine.id, machine: machine.name)
        let output = String(decoding: result.standardOutput, as: UTF8.self)
        guard result.exitCode == 0 else {
            let said = result.standardError.isEmpty ? output : String(decoding: result.standardError, as: UTF8.self)
            throw ServiceError.guestRequestFailed(
                "Android did not install the app: \(said.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        return output
    }

    // "Success: created install session [1234]"
    static func session(in output: String) -> String? {
        guard let match = output.firstMatch(of: /install session \[([0-9]{1,10})\]/) else { return nil }
        return String(match.1)
    }
}
