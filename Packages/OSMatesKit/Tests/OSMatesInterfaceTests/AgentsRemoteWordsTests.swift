import Foundation
import OSMatesDomain
import OSMatesPresentation
import Testing

@testable import OSMatesInterface

// Settings > Agents and Settings > Remote in words: one fact a line, never joined with a middle dot (ADR-0155).
@Suite struct AgentsRemoteWordsTests {
    static func file(_ path: String, _ state: AgentApp.State) -> AgentApp.File {
        AgentApp.File(url: URL(filePath: "/Users/alex/\(path)"), path: "~/\(path)", state: state)
    }

    @Test func aRowSaysItsStateEachFilesWhenTheyDifferOrWhyItCantBeRead() {
        let cursor = AgentApp(
            id: "cursor", name: "Cursor", installed: .yes, files: [Self.file(".cursor/mcp.json", .connected(.full))],
            nextStep: .restart)
        #expect(AgentAppWords.detail(of: cursor) == "Connected with Full tools")

        let xcode = AgentApp(
            id: "xcode", name: "Xcode", installed: .yes,
            files: [
                Self.file("Library/Developer/Xcode/CodingAssistant/ClaudeAgentConfig/.claude.json", .connected(.full)),
                Self.file("Library/Developer/Xcode/CodingAssistant/codex/config.toml", .notConnected),
            ], nextStep: .restart)
        #expect(
            AgentAppWords.detail(of: xcode) == """
                ~/Library/Developer/Xcode/CodingAssistant/ClaudeAgentConfig/.claude.json: Connected with Full tools
                ~/Library/Developer/Xcode/CodingAssistant/codex/config.toml: Not Connected
                """)
        #expect(AgentAppWords.state(xcode.state) == "Connected in Some of Its Settings")

        let reason = "~/.zed/settings.json, line 4: a value was expected after the colon."
        let zed = AgentApp(
            id: "zed", name: "Zed", installed: .unknown, files: [Self.file(".zed/settings.json", .unreadable(reason))],
            nextStep: .restart)
        #expect(AgentAppWords.detail(of: zed) == reason)
    }

    @Test func aTokenSaysOneFactALine() {
        let now = Date(timeIntervalSince1970: 1_793_700_000)
        let token = RemoteToken(name: "ci", profile: .readOnly, createdAt: now, lastUsedAt: nil)
        #expect(RemoteWords.token(token, sessions: 0) == "Read Only tools")
        #expect(RemoteWords.token(token, sessions: 1) == "Read Only tools\n1 session now")
        #expect(RemoteWords.token(token, sessions: 2) == "Read Only tools\n2 sessions now")
        let expiring = RemoteToken(
            name: "ci", profile: .operator, createdAt: now, expiresAt: now.addingTimeInterval(86_400 * 30))
        let lines = RemoteWords.token(expiring, sessions: 0).split(separator: "\n")
        #expect(lines.count == 2 && lines[0] == "Operator tools" && lines[1].hasPrefix("Expires "))
    }
}
