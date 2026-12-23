import Foundation

// Vectors/screen.txt, which the browser's test reads too.
struct ScreenVectors {
    struct Row {
        var name: String
        var values: [String]
    }

    private let rows: [String: [Row]]

    init() throws {
        let file = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Vectors/screen.txt")
        var rows: [String: [Row]] = [:]
        for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n") where !line.hasPrefix("#") {
            let words = line.split(separator: " ").map(String.init)
            rows[words[0], default: []].append(Row(name: words[1], values: Array(words.dropFirst(2))))
        }
        self.rows = rows
    }

    func rows(_ kind: String) throws -> [Row] {
        guard let found = rows[kind] else { throw CocoaError(.fileReadCorruptFile) }
        return found
    }

    func messages(_ kind: String) throws -> [(name: String, bytes: Data)] {
        try rows(kind).map { ($0.name, try Self.bytes($0.values[0])) }
    }

    func numbers(_ kind: String) throws -> [String: Int] {
        Dictionary(uniqueKeysWithValues: try rows(kind).map { ($0.name, Int($0.values[0]) ?? -1) })
    }

    private static func bytes(_ hex: String) throws -> Data {
        guard hex != "-" else { return Data() }
        let digits = Array(hex)
        guard digits.count.isMultiple(of: 2) else { throw CocoaError(.fileReadCorruptFile) }
        return Data(
            try stride(from: 0, to: digits.count, by: 2).map { at in
                guard let byte = UInt8(String(digits[at...at + 1]), radix: 16) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                return byte
            })
    }
}
