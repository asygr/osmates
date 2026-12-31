import Foundation
import OSMatesDomain

// Files the person drops on an Android machine's window: APK files install as one app, the others go to its Downloads.
public enum AndroidDrop {
    public enum Step: Hashable, Sendable {
        case copying(Double?)
        case installing(Double?)
    }

    public struct Result: Sendable {
        public var copied = 0
        public var installed = 0
        // Why the app didn't install; the other files are in Android all the same.
        public var refusal: (any Error)?
    }

    // Unpacks into a hidden folder first, which Android's media scan passes over, and never replaces a file.
    static let unpack = """
        cd /sdcard/Download && tar -x -f - || exit
        for file in "$1"/* "$1"/.[!.]*; do
          [ -e "$file" ] || continue
          name=${file##*/}
          case $name in
            ?*.*) stem=${name%.*}; end=.${name##*.} ;;
            *) stem=$name; end= ;;
          esac
          free=$name
          number=0
          while [ -e "$free" ]; do
            number=$((number + 1))
            free="$stem ($number)$end"
          done
          mv "$file" "./$free" || exit
        done
        rm -rf "$1"
        """

    static func copy(
        _ paths: [String], host: any HostFileSystem,
        start: @escaping @Sendable (GuestProcessRequest) async throws -> any GuestProcessChannel,
        progress: @Sendable (Double?) async -> Void
    ) async throws {
        _ = try ClipboardFiles.unixNames(of: paths)
        let bytes = try paths.reduce(UInt64(0)) { $0 + (try host.item(at: $1)?.size ?? 0) }
        let folder = ".osmates-" + ClipboardFiles.folderName()
        let archive = try host.archive(items: paths, under: folder)
        let channel: any GuestProcessChannel
        do {
            channel = try await start(
                GuestProcessRequest(["sh", "-c", unpack, "sh", folder], takesInput: true))
        } catch {
            await archive.cancel()
            throw error
        }
        do {
            _ = try await GuestArchiveStream.send(
                archive, to: channel, failure: "Android could not store the files"
            ) { sent in
                await progress(bytes > 0 ? min(1, Double(sent) / Double(bytes)) : nil)
            }
        } catch {
            await Task {
                let request = GuestProcessRequest(["rm", "-rf", "/sdcard/Download/" + folder])
                guard let channel = try? await start(request) else { return }
                _ = try? await channel.complete(input: nil, outputLimit: 0)
                await channel.releaseWhenAnswered()
            }.value
            throw error
        }
    }
}

extension VirtualMachineRunner {
    public func dropInAndroid(
        _ files: [String], progress: @escaping @Sendable (AndroidDrop.Step) async -> Void
    ) async throws -> AndroidDrop.Result {
        guard let host = clipboardHost?.files, dragSystem == .android else {
            throw ServiceError.guestFeatureUnavailable(.dragAndDrop(.notOnThisGuest(nil)))
        }
        guard !files.isEmpty else { throw ServiceError.invalidInput("Nothing was dropped.") }
        try await requireDragAndDrop()
        // A folder's file URL ends with a slash.
        let paths = files.map { $0.count > 1 && $0.hasSuffix("/") ? String($0.dropLast()) : $0 }
        let apps = try paths.filter { try AppInstall.isAPK($0) && host.item(at: $0)?.kind == .file }
        let others = paths.filter { !apps.contains($0) }
        let name = machineName
        return try await withGuestAgent(waiting: timing.pasteWait) { agent in
            let start: @Sendable (GuestProcessRequest) async throws -> any GuestProcessChannel = { request in
                let started = try await agent.startProcess(request, id: GuestProcessID.makeProcess(), again: false)
                return AgentProcessChannel(agent: agent, process: started.process)
            }
            var result = AndroidDrop.Result()
            if !others.isEmpty {
                try await AndroidDrop.copy(others, host: host, start: start) { await progress(.copying($0)) }
                result.copied = others.count
            }
            guard !apps.isEmpty else { return result }
            do {
                _ = try await AppInstall(host: host, start: start).install(apps, in: name) {
                    await progress(.installing($0.fraction))
                }
                result.installed = apps.count
            } catch {
                result.refusal = error
            }
            return result
        }
    }
}
