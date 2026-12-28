import Foundation
import OSMatesDomain

// Installs an app in a running Android machine through its own package manager, in one session for all its APK files.
struct AppInstall: Sendable {
    let host: any HostFileSystem
    let start: @Sendable (GuestProcessRequest) async throws -> any GuestProcessChannel

    static let maximumFiles = 256

    static func isAPK(_ file: String) -> Bool {
        file.lowercased().hasSuffix(".apk")
    }

    func install(
        _ files: [String], in machine: String, progress: @escaping FileTransfers.Progress
    ) async throws -> AppInstallResult {
        let sizes = try sizes(of: files)
        let total = sizes.reduce(0, +)
        await progress(JobProgress(message: "Waiting for Android to start"))
        try await waitForStart(in: machine)
        let created = try await package(["install-create", "-S", "\(total)"])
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
                let channel: any GuestProcessChannel
                do {
                    channel = try await start(GuestProcessRequest(Self.manager + write, takesInput: true))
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
            await progress(JobProgress(message: "Installing in \(host: machine)"))
            _ = try await package(["install-commit", session])
            return AppInstallResult(files: files.count, bytes: sent)
        } catch {
            // Android keeps an open session's files; a cancelled job closes it too.
            await Task { _ = try? await package(["install-abandon", session]) }.value
            throw error
        }
    }

    private static let manager = ["cmd", "package"]
    private static let started = "until [ \"$(getprop sys.boot_completed)\" = 1 ]; do sleep 1; done"

    // adbd answers before Android has its package manager.
    private func waitForStart(in machine: String) async throws {
        let command = GuestCommand(["sh", "-c", Self.started], timeout: .seconds(5 * 60))
        let channel = try await start(command.process)
        let result = try await channel.complete(input: nil, outputLimit: command.outputLimit)
        await channel.releaseWhenAnswered()
        guard result.exitCode == 0 else {
            throw ServiceError.guestRequestFailed("Android in \(machine) hasn't finished starting.")
        }
    }

    private func sizes(of files: [String]) throws -> [UInt64] {
        guard (1...Self.maximumFiles).contains(files.count) else {
            throw ServiceError.invalidGuestRequest("An app is 1 to \(Self.maximumFiles) APK files.")
        }
        return try files.map { file in
            guard let item = try host.item(at: file) else {
                throw ServiceError.invalidGuestRequest("\(file) does not exist on this Mac.")
            }
            guard item.kind == .file, item.size > 0, Self.isAPK(file) else {
                throw ServiceError.invalidGuestRequest("\(file) is not an APK file.")
            }
            return item.size
        }
    }

    // What the package manager said, or its reason as the error.
    private func package(_ arguments: [String]) async throws -> String {
        let command = GuestCommand(Self.manager + arguments, timeout: .seconds(15 * 60))
        let channel = try await start(command.process)
        let result = try await channel.complete(input: nil, outputLimit: command.outputLimit)
        await channel.releaseWhenAnswered()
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
