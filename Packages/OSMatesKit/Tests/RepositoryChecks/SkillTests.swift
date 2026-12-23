import Foundation
import OSMatesMCP
import Testing

// The Claude Code plugin's skill, which `osmates mcp` also serves: what it may run, and the
// commands and tools it names (ADR-0143 point 11, ADR-0241).
@Suite(.timeLimit(.minutes(1))) struct SkillTests {
    static func skill() throws -> String {
        try String(
            contentsOf: ReferenceTests.repository.appending(path: "plugins/osmates/skills/osmates/SKILL.md"),
            encoding: .utf8)
    }

    @Test func allowsOnlyTheAgentCommandsAndTheirFiles() throws {
        let front = try #require(MCPSkill.frontmatter(of: try Self.skill()), "front matter of one JSON value a line")

        #expect(Set(front.keys) == ["name", "description", "allowed-tools"])
        #expect(
            front["allowed-tools"] == ["Bash(osmates agent *)", "Read(~/Library/Caches/com.osmates.OSMates/agent/**)"])
    }

    // The copy `osmates mcp` serves is this file, byte for byte.
    @Test func isWhatTheServerServes() throws {
        let file = try Self.skill()
        #expect(Array(VirtualMachineToolbox.skillText.utf8) == Array(file.utf8))
        #expect(MCPSkill(path: "osmates", files: ["SKILL.md": file]) != nil)
    }

    @Test func namesCommandsAndToolsThatExist() throws {
        let text = try Self.skill()
        let agent = try #require(try ReferenceTests.cli().subcommands["agent"])
        var named = 0
        for match in text.matches(of: /osmates agent ([a-z-]+)(?: (read|write)\b)?/) {
            named += 1
            let command = try #require(agent.subcommands[String(match.1)], "osmates agent \(match.1)")
            if let sub = match.2 {
                #expect(command.subcommands[String(sub)] != nil, "osmates agent \(match.1) \(sub)")
            }
        }
        #expect(named >= 4)
        let tools = Set(VirtualMachineToolbox.allTools.map(\.name))
        for match in text.matches(of: /\b((?:vm|job|screen|control)_[a-z_]+|input_actions|type_text|element_action)\b/)
        {
            #expect(tools.contains(String(match.1)), "\(match.1)")
        }
    }
}
