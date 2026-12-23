import Foundation
import Testing

// The release notes in docs/releases against the reference that `make docs-reference` writes from the build.
@Suite(.timeLimit(.minutes(1))) struct ReferenceTests {
    static let repository = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    struct Page {
        let path: String
        let lines: [String]

        // Each line outside fenced code, with its number.
        var prose: [(number: Int, text: String)] {
            var fenced = false
            return lines.enumerated().compactMap { index, line in
                if line.hasPrefix("```") {
                    fenced.toggle()
                    return nil
                }
                return fenced ? nil : (index + 1, line)
            }
        }

        // Each line of fenced code, joined with the next when it ends with a backslash, with its first line's number.
        var code: [(number: Int, text: String)] {
            var fenced = false
            var result: [(number: Int, text: String)] = []
            var pending: (number: Int, text: String)?
            for (index, line) in lines.enumerated() {
                if line.hasPrefix("```") {
                    fenced.toggle()
                    continue
                }
                guard fenced else { continue }
                let joined = pending.map { ($0.number, $0.text + " " + line) } ?? (index + 1, line)
                if joined.1.hasSuffix("\\") {
                    pending = (joined.0, String(joined.1.dropLast()))
                } else {
                    pending = nil
                    result.append(joined)
                }
            }
            return result
        }

        // Each code span in prose that starts with `osmates `, with its line's number.
        var spans: [(number: Int, text: String)] {
            prose.flatMap { number, line in
                line.matches(of: /`([^`]+)`/).map { String($0.1) }.filter { $0.hasPrefix("osmates ") }.map {
                    (number, $0)
                }
            }
        }

        func at(_ number: Int) -> String {
            "\(path):\(number)"
        }
    }

    static func pages(in folder: String) throws -> [Page] {
        let url = repository.appending(path: folder)
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: url.path).filter { $0.hasSuffix(".md") }.sorted()
            .map { name in
                let text = try String(contentsOf: url.appending(path: name), encoding: .utf8)
                return Page(path: "\(folder)/\(name)", lines: text.components(separatedBy: "\n"))
            }
    }

    static func releaseNotes() throws -> [Page] {
        try pages(in: "docs/releases")
    }

    static func json(_ path: String) throws -> Any {
        try JSONSerialization.jsonObject(with: Data(contentsOf: repository.appending(path: path)))
    }

    // A command's subcommands and options, from ToolInfoV0 in docs/reference/cli.json.
    struct Command {
        var subcommands: [String: Command] = [:]
        var defaultSubcommand: String?
        var options: Set<String> = ["--help"]
        var takesArguments = false

        init(_ info: [String: Any]) {
            for argument in info["arguments"] as? [[String: Any]] ?? [] {
                let names = argument["names"] as? [[String: Any]] ?? []
                options.formUnion(names.compactMap { $0["name"] as? String }.map { "--" + $0 })
                takesArguments = takesArguments || argument["kind"] as? String == "positional"
            }
            for subcommand in info["subcommands"] as? [[String: Any]] ?? [] {
                if let name = subcommand["commandName"] as? String {
                    subcommands[name] = Command(subcommand)
                }
            }
            defaultSubcommand = info["defaultSubcommand"] as? String
        }
    }

    static func cli() throws -> Command {
        let reference = try #require(try json("docs/reference/cli.json") as? [String: Any])
        return Command(try #require(reference["command"] as? [String: Any]))
    }

    static func tools() throws -> Set<String> {
        let reference = try #require(try json("docs/reference/mcp.json") as? [String: Any])
        return Set((reference["tools"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String })
    }

    // The words of a command line that name no subcommand or long option of the reference.
    static func unknown(in line: String, root: Command) -> [String] {
        var words = line.split(separator: " ").map(String.init)[...]
        var command = root
        words = words.drop { $0 == "$" }.dropFirst()
        while let word = words.first, let subcommand = command.subcommands[word] {
            command = subcommand
            words = words.dropFirst()
        }
        var unknown: [String] = []
        if let word = words.first, !word.hasPrefix("-"), !command.takesArguments, command.defaultSubcommand == nil {
            unknown.append(word)
        }
        let fallback = command.defaultSubcommand.flatMap { command.subcommands[$0] }
        for word in words.prefix(while: { !["--", "|", "&&"].contains($0) }) where word.hasPrefix("--") {
            let option = String(word.prefix { $0 != "=" })
            if !command.options.contains(option), fallback?.options.contains(option) != true {
                unknown.append(option)
            }
        }
        return unknown
    }

    @Test func commandsAreInTheReference() throws {
        let root = try Self.cli()
        for page in try Self.releaseNotes() {
            for (number, line) in page.code + page.spans where line.contains(/^(\$ )?osmates\s/) {
                let unknown = Self.unknown(in: line, root: root)
                #expect(unknown.isEmpty, "\(page.at(number)): \(unknown) in \(line)")
            }
        }
    }

    @Test func unknownWordsAreFound() throws {
        let root = try Self.cli()
        #expect(Self.unknown(in: "$ osmates vm create dev --json", root: root).isEmpty)
        #expect(Self.unknown(in: "osmates vm nope dev", root: root) == ["nope"])
        #expect(Self.unknown(in: "osmates vm start dev --nope=1 -- ls --all", root: root) == ["--nope"])
    }

    @Test func toolNamesAreTools() throws {
        let tools = try Self.tools()
        let prefixes = Set(tools.compactMap { $0.split(separator: "_").first.map(String.init) })
        for page in try Self.releaseNotes() {
            for (number, line) in page.prose {
                for match in line.matches(of: /`([a-z]+)_([a-z0-9_]+)`/) where prefixes.contains(String(match.1)) {
                    let name = "\(match.1)_\(match.2)"
                    #expect(tools.contains(name), "\(page.at(number)): \(name) is not a tool")
                }
            }
        }
    }

    // The site renders Markdown without raw HTML, and GitHub would hide a tag; a placeholder like <machine> goes in
    // code.
    @Test func releaseNotesHaveNoRawHTML() throws {
        for page in try Self.releaseNotes() {
            for (number, line) in page.prose {
                let text = line.replacing(/`[^`]*`/, with: "")
                for match in text.matches(of: /<[A-Za-z\/!?][^>]*>/) {
                    let tag = String(match.output)
                    guard !tag.hasPrefix("<https://"), !tag.hasPrefix("<mailto:") else { continue }
                    Issue.record("\(page.at(number)): raw HTML \(tag)")
                }
            }
        }
    }
}
