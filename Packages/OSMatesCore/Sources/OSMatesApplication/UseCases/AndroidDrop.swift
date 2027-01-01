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
        // The Mac's symbolic links, which Android's shared storage takes none of.
        public var leftOutLinks: SymbolicLinks?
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

    // The files and folders to copy, with the links that stay out of them.
    static func measure(_ paths: [String], host: any HostFileSystem) throws -> (
        paths: [String], bytes: UInt64, links: SymbolicLinks
    ) {
        var copied: [String] = []
        var bytes: UInt64 = 0
        var links = SymbolicLinks()
        for path in paths {
            let item = try ClipboardFiles.item(at: path, of: host)
            links.add(item.links)
            guard !item.isLink else { continue }
            bytes += item.size
            copied.append(path)
        }
        return (copied, bytes, links)
    }

    static func copy(
        _ paths: [String], bytes: UInt64, host: any HostFileSystem,
        start: @escaping @Sendable (GuestProcessRequest) async throws -> any GuestProcessChannel,
        progress: @Sendable (Double?) async -> Void
    ) async throws {
        _ = try ClipboardFiles.unixNames(of: paths)
        let folder = ".osmates-" + ClipboardFiles.folderName()
        let archive = try host.archive(items: paths, under: folder, keepingLinks: false)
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
        let apps = try paths.filter { path in
            guard AppInstall.isAPK(path), let item = try host.item(at: path) else { return false }
            return item.kind == .file && !item.isLink
        }
        let (others, bytes, links) = try AndroidDrop.measure(paths.filter { !apps.contains($0) }, host: host)
        guard !others.isEmpty || !apps.isEmpty else {
            throw ServiceError.clipboardLeftOut(FailureReason(ClipboardError.onlyLinks))
        }
        let name = machineName
        return try await withGuestAgent(waiting: timing.pasteWait) { agent in
            let start: @Sendable (GuestProcessRequest) async throws -> any GuestProcessChannel = { request in
                let started = try await agent.startProcess(request, id: GuestProcessID.makeProcess(), again: false)
                return AgentProcessChannel(agent: agent, process: started.process)
            }
            var result = AndroidDrop.Result()
            result.leftOutLinks = links.count > 0 ? links : nil
            if !others.isEmpty {
                try await AndroidDrop.copy(others, bytes: bytes, host: host, start: start) {
                    await progress(.copying($0))
                }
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
