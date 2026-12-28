import Darwin
import Foundation

// A Unix socket whose every connection goes on to adbd, for a program that brings an adb client of its own.
enum BridgeSocket {
    static func listen(at path: String, connect: @escaping @Sendable () async throws -> FileHandle) throws {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let fits = withUnsafeMutableBytes(of: &address.sun_path) { room in
            guard path.utf8.count < room.count else { return false }
            room.copyBytes(from: path.utf8)
            return true
        }
        guard fits else { throw ProbeError.usage("\(path) is too long for a socket") }
        unlink(path)
        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, chmod(path, 0o600) == 0, Darwin.listen(listener, 8) == 0 else {
            throw ProbeError.usage("\(path): \(String(cString: strerror(errno)))")
        }
        Thread.detachNewThread {
            while case let client = accept(listener, nil, nil), client >= 0 {
                Task {
                    do {
                        let guest = try await connect()
                        copy(from: client, to: guest)
                        copy(from: guest, to: client)
                    } catch {
                        print("bridge: \(error)")
                        close(client)
                    }
                }
            }
        }
    }

    // Each direction holds the guest's handle, which closes with the last of them.
    private static func copy(from client: Int32, to guest: FileHandle) {
        Thread.detachNewThread {
            pump(client, guest.fileDescriptor)
            withExtendedLifetime(guest) {}
        }
    }

    private static func copy(from guest: FileHandle, to client: Int32) {
        Thread.detachNewThread {
            pump(guest.fileDescriptor, client)
            withExtendedLifetime(guest) {}
        }
    }

    // One side's end ends both, as adbd has no use for half a connection.
    private static func pump(_ source: Int32, _ target: Int32) {
        for end in [source, target] {
            var on: Int32 = 1
            setsockopt(end, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        }
        var bytes = [UInt8](repeating: 0, count: 256 << 10)
        copying: while true {
            let count = read(source, &bytes, bytes.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { break }
            var done = 0
            while done < count {
                let written = bytes.withUnsafeBytes { write(target, $0.baseAddress?.advanced(by: done), count - done) }
                if written < 0, errno == EINTR { continue }
                guard written > 0 else { break copying }
                done += written
            }
        }
        shutdown(source, SHUT_RDWR)
        shutdown(target, SHUT_RDWR)
    }
}
