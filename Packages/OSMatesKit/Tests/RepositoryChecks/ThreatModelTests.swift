import Foundation
import Testing

// docs/threat-model.md against the fuzz corpus: every parser has a target with a corpus or a reason, and
// every corpus a row (ADR-0103).
@Suite(.timeLimit(.minutes(1))) struct ThreatModelTests {
    static let repository = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let swiftCorpus = repository.appending(path: "Packages/OSMatesKit/Fuzz", directoryHint: .isDirectory)
    static let agentFuzz = repository.appending(path: "osmates-agent/fuzz", directoryHint: .isDirectory)

    let lines: [String]

    init() throws {
        let text = try String(contentsOf: Self.repository.appending(path: "docs/threat-model.md"), encoding: .utf8)
        lines = text.components(separatedBy: "\n")
    }

    // The lines of the `## <title>` section, up to the next `## `.
    func section(_ title: String) -> [String] {
        guard let start = lines.firstIndex(of: "## \(title)") else { return [] }
        let rest = lines[(start + 1)...]
        return Array(rest.prefix { !$0.hasPrefix("## ") })
    }

    // The Target cell of each data row of the Parsers table.
    var targets: [String] {
        section("Parsers").filter { $0.hasPrefix("|") }.dropFirst(2).compactMap { row in
            row.split(separator: "|", omittingEmptySubsequences: false).dropLast().last
                .map { $0.trimmingCharacters(in: .whitespaces) }
        }
    }

    var targetNames: [String] {
        targets.compactMap { cell in
            guard cell.hasPrefix("`"), cell.hasSuffix("`"), cell.count > 2 else { return nil }
            return String(cell.dropFirst().dropLast())
        }
    }

    static func files(in folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") }
            .sorted()
    }

    static func hasRegularFile(in folder: URL) -> Bool {
        files(in: folder).contains { name in
            (try? folder.appending(path: name).resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }
    }

    @Test func everyParserHasATargetOrAReason() {
        #expect(targets.count > 10)
        for cell in targets {
            let isTarget = cell.wholeMatch(of: /`[a-z0-9_-]+`/) != nil
            let isReason = cell.hasPrefix("none: ") && cell.count > "none: ".count
            #expect(isTarget || isReason, "\(cell)")
        }
    }

    @Test func everyTargetHasACorpus() {
        for name in targetNames {
            if name.hasPrefix("agent_") {
                #expect(Self.hasRegularFile(in: Self.agentFuzz.appending(path: "corpus/\(name)")), "\(name)")
                #expect(
                    FileManager.default.fileExists(
                        atPath: Self.agentFuzz.appending(path: "fuzz_targets/\(name).rs").path),
                    "\(name)")
            } else {
                #expect(Self.hasRegularFile(in: Self.swiftCorpus.appending(path: name)), "\(name)")
            }
        }
    }

    @Test func everyCorpusHasARow() {
        let named = Set(targetNames)
        let folders = Self.files(in: Self.swiftCorpus) + Self.files(in: Self.agentFuzz.appending(path: "corpus"))
        let agentTargets = Self.files(in: Self.agentFuzz.appending(path: "fuzz_targets")).map {
            String($0.dropLast(".rs".count))
        }
        #expect(!folders.isEmpty)
        for name in folders + agentTargets {
            #expect(named.contains(name), "\(name) has no row in the Parsers table")
        }
    }

    // The fuzzed parsers belong in the coverage table (ADR-0103).
    @Test func notYetFuzzedListsNoFuzzedParser() {
        #expect(
            !section("Not yet fuzzed").contains { line in
                targetNames.contains { name in line.contains("`\(name)`") }
            })
    }
}
