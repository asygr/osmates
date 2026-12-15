import CryptoKit
import Foundation

// Made once per set of files and format in a test process; tests only read the image.
public enum HybridImage {
    // diskutil attaches an HFS+ image named .dmg, not .iso.
    public static func make(
        _ files: [String: Data], format: [String] = ["-udf", "-udf-version", "1.50"], pathExtension: String = "iso"
    ) async throws -> URL {
        try await made.image(files, format: format, pathExtension: pathExtension)
    }

    private static let made = Made()

    private actor Made {
        let folder = FileManager.default.temporaryDirectory.appending(
            path: "osmates-hybrid-images-\(getpid())", directoryHint: .isDirectory)
        var images: [String: Task<URL, any Error>] = [:]

        func image(_ files: [String: Data], format: [String], pathExtension: String) async throws -> URL {
            var hash = SHA256()
            for (path, data) in files.sorted(by: { $0.key < $1.key }) {
                hash.update(data: Data("\(path)\u{0}\(data.count)\u{0}".utf8) + data)
            }
            hash.update(data: Data((format + [pathExtension]).joined(separator: "\u{0}").utf8))
            let key = hash.finalize().map { String(format: "%02x", $0) }.joined()
            if let made = images[key] {
                return try await made.value
            }
            let image = folder.appending(path: "\(key).\(pathExtension)")
            let contents = folder.appending(path: key, directoryHint: .isDirectory)
            let made = Task { try await Self.make(image, of: files, format: format, from: contents) }
            images[key] = made
            return try await made.value
        }

        static func make(_ image: URL, of files: [String: Data], format: [String], from contents: URL) async throws
            -> URL
        {
            for (path, data) in files {
                let file = contents.appending(path: path)
                try FileManager.default.createDirectory(
                    at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: file)
            }
            let made = try await HostTool.run(
                "/usr/bin/hdiutil", ["makehybrid", "-quiet", "-o", image.path] + format + [contents.path])
            guard made.status == 0 else {
                throw Failed(status: made.status, output: String(decoding: made.output + made.errors, as: UTF8.self))
            }
            return image
        }
    }

    public struct Failed: Error, CustomStringConvertible {
        public let status: Int32
        public let output: String

        public var description: String { "hdiutil makehybrid exited with \(status): \(output)" }
    }
}
